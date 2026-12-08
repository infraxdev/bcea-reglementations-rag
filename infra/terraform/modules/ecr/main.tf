# Two repositories, both tagged by git SHA from CI:
# - bceao-rag:     the single Python image serving both the api and worker Deployments
#                  (repo root Dockerfile; .github/workflows/cd.yaml, one copy per account).
# - bceao-rag-web: the static frontend served by nginx (web/Dockerfile;
#                  .github/workflows/cd-web.yaml). It's a separate build on a separate
#                  release cadence, so it gets its own repo and lifecycle policy.

resource "aws_ecr_repository" "app" {
  name                 = "bceao-rag"
  image_tag_mutability = "IMMUTABLE"

  image_scanning_configuration {
    scan_on_push = true
  }

  tags = var.tags
}

resource "aws_ecr_lifecycle_policy" "app" {
  repository = aws_ecr_repository.app.name

  policy = jsonencode({
    rules = [
      {
        rulePriority = 1
        description  = "Keep the last ${var.keep_last_n} images; expire the rest"
        selection = {
          tagStatus   = "any"
          countType   = "imageCountMoreThan"
          countNumber = var.keep_last_n
        }
        action = { type = "expire" }
      }
    ]
  })
}

resource "aws_ecr_repository" "web" {
  name                 = "bceao-rag-web"
  image_tag_mutability = "IMMUTABLE"

  image_scanning_configuration {
    scan_on_push = true
  }

  tags = var.tags
}

resource "aws_ecr_lifecycle_policy" "web" {
  repository = aws_ecr_repository.web.name

  policy = jsonencode({
    rules = [
      {
        rulePriority = 1
        description  = "Keep the last ${var.keep_last_n} images; expire the rest"
        selection = {
          tagStatus   = "any"
          countType   = "imageCountMoreThan"
          countNumber = var.keep_last_n
        }
        action = { type = "expire" }
      }
    ]
  })
}

# --- BuildKit layer caches (CI only, never deployed) ---
# docker buildx --cache-to type=registry writes one cache manifest per branch here
# (tag = branch name), so CD builds reuse unchanged layers (apt, pip/torch, baked models)
# instead of rebuilding them on every push. They're separate repos because the image repos
# above are IMMUTABLE, and a cache tag has to be overwritten on every build.
resource "aws_ecr_repository" "buildcache" {
  for_each = toset(["bceao-rag-buildcache", "bceao-rag-web-buildcache"])

  name                 = each.key
  image_tag_mutability = "MUTABLE"
  force_delete         = true # only disposable cache in here

  tags = var.tags
}

resource "aws_ecr_lifecycle_policy" "buildcache" {
  for_each   = aws_ecr_repository.buildcache
  repository = each.value.name

  # Each build replaces its branch tag, leaving the previous cache manifest untagged;
  # drop those. Layers the current tagged manifests still reference are kept.
  policy = jsonencode({
    rules = [
      {
        rulePriority = 1
        description  = "Expire superseded (untagged) cache manifests after a day"
        selection = {
          tagStatus   = "untagged"
          countType   = "sinceImagePushed"
          countUnit   = "days"
          countNumber = 1
        }
        action = { type = "expire" }
      }
    ]
  })
}
