# Secrets Manager entries for the values app/config.py reads as env vars but that must
# never live in a ConfigMap or tfvars file (docs/aws-architecture.md §4). Terraform only
# creates the *secret container* here — the actual value is populated out-of-band
# (console, `aws secretsmanager put-secret-value`, or a separate restricted pipeline)
# so it never appears in Terraform state or a PR diff. The External Secrets Operator
# then syncs these into a native k8s Secret that the API/worker Deployments mount as
# the exact env var names app/config.py already expects.

resource "aws_secretsmanager_secret" "this" {
  for_each = toset(var.secret_names)

  name                    = "bceao-rag/${var.environment}/${each.value}"
  recovery_window_in_days = var.recovery_window_days

  tags = var.tags
}

# The secret *value* is deliberately not a Terraform resource: an
# aws_secretsmanager_secret_version is read back on every refresh with
# secretsmanager:GetSecretValue, which (a) the read-only PR plan role can't do, and
# (b) copies the real value into Terraform state.
#
# Instead, a one-shot seed runs at apply time when a secret is first created (or
# recreated). It writes an initial value only if the secret has no version yet, so it
# never overwrites a value someone set or rotated. The value comes from, in order:
#   1. env var SEED_<NAME> on the machine running `terraform apply` (CI passes GitHub
#      Environment secrets through, see .github/workflows/terraform.yaml)
#   2. a random 64-char hex string, for names in var.generated_secret_names
#   3. "REPLACE_ME", so ESO has something to sync until a human sets the real value
# It runs through the AWS CLI with the apply credentials; nothing lands in state, and
# the plan never touches it. Later rotations: `aws secretsmanager put-secret-value`.
resource "terraform_data" "seed" {
  for_each = aws_secretsmanager_secret.this

  triggers_replace = [each.value.arn]

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    environment = {
      SECRET_ID = each.value.arn
      SEED_VAR  = "SEED_${each.key}"
      GENERATE  = contains(var.generated_secret_names, each.key) ? "1" : "0"
      REGION    = data.aws_region.current.name
    }
    command = <<-EOT
      set -euo pipefail
      count=$(aws secretsmanager list-secret-version-ids --region "$REGION" \
        --secret-id "$SECRET_ID" --query 'length(Versions)' --output text)
      if [ "$count" != "0" ]; then
        echo "$SEED_VAR: secret already has a value, leaving it alone"
        exit 0
      fi
      value=$(printenv "$SEED_VAR" || true)
      if [ -n "$value" ]; then source="$SEED_VAR"
      elif [ "$GENERATE" = "1" ]; then value=$(openssl rand -hex 32); source="generated"
      else value="REPLACE_ME"; source="placeholder"
      fi
      tmp=$(mktemp); trap 'rm -f "$tmp"' EXIT
      printf '%s' "$value" > "$tmp"
      aws secretsmanager put-secret-value --region "$REGION" \
        --secret-id "$SECRET_ID" --secret-string "file://$tmp" >/dev/null
      echo "$SEED_VAR: seeded from $source"
    EOT
  }
}

data "aws_region" "current" {}

# Earlier versions created a REPLACE_ME placeholder version per secret. Forget those in
# state without deleting anything in AWS (the real values live in newer versions).
removed {
  from = aws_secretsmanager_secret_version.placeholder

  lifecycle {
    destroy = false
  }
}
