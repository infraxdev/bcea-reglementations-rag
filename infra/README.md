# Infrastructure

Implements `docs/aws-architecture.md`. Read that first — this is the "how", that's the
"why". Three layers, applied in order:

```
infra/
├── terraform/        # AWS account-level resources: VPC, EKS, IAM/IRSA, S3, DynamoDB,
│                      # SQS, Secrets Manager, ECR, WAF — one state per environment
├── kubernetes/        # Everything that runs inside the cluster: add-ons (Helm) +
│                      # this app's own Deployments/StatefulSets (Kustomize), wired
│                      # together via Argo CD (GitOps — this repo is the source of truth)
└── scripts/           # One-off operator helpers that don't belong in CI
```

## Bootstrap order (first time, per AWS account)

1. **Terraform remote state backend** — `infra/terraform/bootstrap/` creates the S3
   bucket + DynamoDB lock table every environment's `backend.tf` points at. Applied
   once, locally, with local state (nothing else to point it at yet):
   ```bash
   cd infra/terraform/bootstrap
   terraform init
   terraform apply -var="account_name=nonprod"   # or "prod" in the prod account
   ```
   The same apply creates the GitHub Actions OIDC provider and the three CI roles
   (`github-oidc.tf`: no static AWS keys in CI). Hand their ARNs to the workflows as
   repo variables:
   ```bash
   gh variable set AWS_CI_ROLE_ARN       --body "$(terraform output -raw github_ci_role_arn)"
   gh variable set AWS_TF_PLAN_ROLE_ARN  --body "$(terraform output -raw github_tf_plan_role_arn)"
   gh variable set AWS_TF_APPLY_ROLE_ARN --body "$(terraform output -raw github_tf_apply_role_arn)"
   ```
   The `dev`, `staging` and `prod` GitHub Environments must exist in the repo settings:
   the roles' trust policies are pinned to them. Prod lives in its own AWS account, so
   after running bootstrap there, set its roles as **`prod` environment variables**
   (they override the repo-level nonprod ones for jobs running under `prod`), plus
   one repo variable for PR plans (PR jobs can't use an environment):
   ```bash
   gh variable set AWS_CI_ROLE_ARN       --env prod --body "<prod github_ci_role_arn>"
   gh variable set AWS_TF_APPLY_ROLE_ARN --env prod --body "<prod github_tf_apply_role_arn>"
   gh variable set AWS_PROD_TF_PLAN_ROLE_ARN        --body "<prod github_tf_plan_role_arn>"
   ```
   On the `prod` environment, add required reviewers and restrict deployment branches
   to `releases`.

   **Branches → clusters:**

   | Branch | Deploys to | How |
   |---|---|---|
   | `dev` | dev (+ staging infra) | push → `cd.yaml` / `cd-web.yaml` build, push to nonprod ECR, bump `overlays/dev`; `terraform.yaml` applies dev + staging |
   | `releases` | prod | push → same workflows, gated by the `prod` reviewers, push to prod ECR, bump `overlays/prod`; `terraform.yaml` applies prod |
   | — | staging (app) | `promote.yaml` by hand: pins a dev-built tag in `overlays/staging` on `dev` |

   Ship to prod by merging `dev` into `releases`. Roll prod back with `promote.yaml`
   (environment `prod`, an older tag). The bot pushes image bumps straight to `dev`
   and `releases`: if you protect those branches, let `github-actions[bot]` bypass the
   pull-request rule.

   **Docker layer cache:** CD builds read and write a BuildKit cache in ECR
   (`bceao-rag-buildcache` / `bceao-rag-web-buildcache`, tag = branch, created by
   `modules/ecr`), so unchanged layers (apt, pip/torch, baked models) aren't rebuilt.
   PR builds in `ci.yaml` read the `dev` cache via the tf-plan role but never write it.
   The first build in each account (dev, then prod) is cold.
2. **Environment infra** — `infra/terraform/environments/<env>/`:
   ```bash
   cd infra/terraform/environments/dev
   terraform init
   terraform plan
   terraform apply
   ```
   Note every output — the `kubernetes/` layer below is full of
   `REPLACE_WITH_TERRAFORM_OUTPUT_*` placeholders that these outputs fill in.
3. **Secret values**: `infra/terraform/modules/secrets` creates the Secrets Manager
   containers and seeds a first value once, at creation (never stored in Terraform
   state; see that module's comment). `QDRANT_API_KEY` is generated at random;
   `OPENAI_API_KEY`/`ANTHROPIC_API_KEY` come from `SEED_OPENAI_API_KEY`/
   `SEED_ANTHROPIC_API_KEY` in the environment running `terraform apply` (CI maps them
   from the GitHub Environment secrets `OPENAI_API_KEY`/`ANTHROPIC_API_KEY`), else
   `REPLACE_ME`. To set or rotate a value later:
   ```bash
   aws secretsmanager put-secret-value \
     --secret-id bceao-rag/dev/OPENAI_API_KEY --secret-string "sk-..."
   ```
4. **Point `kubectl` at the new cluster**:
   ```bash
   aws eks update-kubeconfig --name bceao-rag-dev --region eu-west-3
   ```
5. **Namespaces, Argo CD and the app-of-apps**, in one command, from
   `infra/kubernetes/argocd/bootstrap/helmfile.yaml.gotmpl`:
   ```bash
   # Before this step: fill in every REPLACE_WITH_TERRAFORM_OUTPUT_* and
   # REPLACE_WITH_GIT_REPO_URL placeholder across infra/kubernetes/ — grep for them:
   grep -rl "REPLACE_WITH_" infra/kubernetes/
   cd infra/kubernetes/argocd/bootstrap
   helmfile -e dev sync   # or staging / prod
   ```
   It applies `infra/kubernetes/namespaces.yaml` (namespaces are owned there, not by
   any Helm/Kustomize app; see that file's header comment), installs Argo CD with
   `infra/kubernetes/addons/argocd/values.yaml`, then applies the cluster's root
   Application (`dev.yaml` / `staging.yaml` / `prod.yaml`). Re-running it is safe; to
   upgrade Argo CD, bump the chart `version` there and sync again.

   Each cluster gets its own root Application: it renders
   `infra/kubernetes/argocd/apps/` (a small Helm chart) with that cluster's branch
   (`dev` for dev/staging, `releases` for prod) and overlay name. From here, every
   addon and app Argo CD manages (`infra/kubernetes/argocd/apps/templates/*.yaml`)
   syncs itself, and adding a template there onboards something new on every cluster.

## Layout reference

| Path | What |
|---|---|
| `terraform/bootstrap/` | One-time remote-state backend, applied with local state |
| `terraform/modules/` | Reusable building blocks (vpc, eks, irsa, storage, data, queues, secrets, ecr, waf) |
| `terraform/environments/{dev,staging,prod}/` | Composes the modules per environment — the only place `terraform apply` runs |
| `kubernetes/namespaces.yaml` | Every namespace, applied once, outside Helm/Argo CD's ownership |
| `kubernetes/addons/` | Helm `values.yaml` for third-party cluster add-ons (§2/§4/§7 of the architecture doc) |
| `kubernetes/addons/karpenter/nodepools/` | The actual NodePool/EC2NodeClass CRDs — plain manifests, not Helm, since they change far more often than the controller itself |
| `kubernetes/apps/{api,worker,qdrant,ingress}/` | This app's own manifests — Kustomize `base/` + per-environment `overlays/` |
| `kubernetes/argocd/` | The GitOps layer tying all of the above together |
| `scripts/` | Small operator scripts (see below) |

## Placeholders

Every value Terraform doesn't know until `apply`, or that depends on a real domain/
Slack webhook/git remote that doesn't exist yet, is left as an explicit
`REPLACE_WITH_...` string rather than a guess. Find them all with:

```bash
grep -rn "REPLACE_WITH_\|REPLACE_ME" infra/ Dockerfile
```

## What's infra-ready but not yet implemented in `app/`

- `infra/kubernetes/apps/worker/base/deployment.yaml` runs `python -m app.worker`,
  which doesn't exist yet — see `docs/aws-architecture.md` §6/§12 (Phase 1). Until it
  does, don't sync the `worker` Argo CD Application; crawl/ingest keep running
  in-process inside the `api` pod exactly as `app/api/crawl.py`/`app/api/ingest.py` do
  today (Phase 0), which works fine at a single `api` replica.
- `infra/kubernetes/apps/api/base/servicemonitor.yaml` scrapes `/metrics`, which the
  FastAPI app doesn't expose yet (no Prometheus instrumentation wired into
  `app/main.py`).
- `infra/kubernetes/addons/observability/tempo/` is ready to receive traces, but
  nothing in `app/` emits OpenTelemetry spans yet.

None of these block Phase 0 — they're here so the infra side doesn't need revisiting
when the app side catches up.
