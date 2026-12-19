# =============================================================================
# FOUNDATION stack — long-lived, cheap, never destroyed between sessions.
#   - 2 ECR repositories (images must survive cluster teardowns)
#   - GitHub OIDC identity provider
#   - IAM role GitHub Actions assumes to push images (one repo + one branch)
#
# These were created by ci-aws-setup.sh in Week 11. scripts/import-foundation.sh
# adopts them into Terraform state instead of recreating them.
# =============================================================================
terraform {
  required_version = ">= 1.6.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }

  # Same state bucket + lock table as Week 8, new key
  backend "s3" {
    bucket         = "ebotprog-terraform-state"
    key            = "capstone/foundation/terraform.tfstate"
    region         = "eu-north-1"
    dynamodb_table = "terraform-locks"
    encrypt        = true
  }
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project   = "devops-capstone"
      Stack     = "foundation"
      ManagedBy = "terraform"
    }
  }
}

variable "region" {
  type    = string
  default = "eu-north-1"
}

variable "github_owner" {
  type    = string
  default = "EbotProg"
}

variable "github_repo" {
  description = "The app repo whose pipeline pushes images (Week 3 repo)"
  type        = string
  default     = "Learning-Devops-Week-3-Docker-Deep-Dive"
}

variable "github_branch" {
  type    = string
  default = "master"
}

variable "ci_role_name" {
  description = "Kept identical to Week 11 so the AWS_ROLE_ARN GitHub variable doesn't change"
  type        = string
  default     = "github-actions-week11-ecr-push"
}

variable "ecr_repositories" {
  type    = set(string)
  default = ["crud-nextjs-frontend", "crud-parse-server-backend"]
}

# -----------------------------------------------------------------------------
# ECR
# -----------------------------------------------------------------------------
resource "aws_ecr_repository" "repos" {
  for_each = var.ecr_repositories

  name = each.key
  # MUTABLE kept from Week 11: re-running a pipeline on the same commit pushes the
  # same SHA tag again. (IMMUTABLE is stricter; listed as a next step.)
  image_tag_mutability = "MUTABLE"

  image_scanning_configuration {
    scan_on_push = true
  }

  lifecycle {
    prevent_destroy = true # images are what ArgoCD deploys — never delete by accident
  }
}

resource "aws_ecr_lifecycle_policy" "repos" {
  for_each   = aws_ecr_repository.repos
  repository = each.value.name

  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Keep the 30 most recent images"
      selection = {
        tagStatus   = "any"
        countType   = "imageCountMoreThan"
        countNumber = 30
      }
      action = { type = "expire" }
    }]
  })
}

# -----------------------------------------------------------------------------
# GitHub OIDC -> CI role
# -----------------------------------------------------------------------------
resource "aws_iam_openid_connect_provider" "github" {
  url             = "https://token.actions.githubusercontent.com"
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = ["6938fd4d98bab03faadb97b34396831e3780aea1"]
}

data "aws_iam_policy_document" "ci_trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    # Owner, repo and branch are exact. Two formats: GitHub's classic `sub`
    # and the newer one with immutable IDs (owner@id/repo@id) your account uses.
    condition {
      test     = "StringLike"
      variable = "token.actions.githubusercontent.com:sub"
      values = [
        "repo:${var.github_owner}/${var.github_repo}:ref:refs/heads/${var.github_branch}",
        "repo:${var.github_owner}@*/${var.github_repo}@*:ref:refs/heads/${var.github_branch}",
      ]
    }
  }
}

resource "aws_iam_role" "ci" {
  name               = var.ci_role_name
  assume_role_policy = data.aws_iam_policy_document.ci_trust.json
}

data "aws_iam_policy_document" "ci_ecr_push" {
  statement {
    sid       = "EcrLogin"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"] # this API has no resource-level permissions
  }

  statement {
    sid = "PushToTheseReposOnly"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:CompleteLayerUpload",
      "ecr:DescribeImages",
      "ecr:InitiateLayerUpload",
      "ecr:PutImage",
      "ecr:UploadLayerPart",
    ]
    resources = [for r in aws_ecr_repository.repos : r.arn]
  }
}

resource "aws_iam_role_policy" "ci_ecr_push" {
  name   = "ecr-push-terraform"
  role   = aws_iam_role.ci.id
  policy = data.aws_iam_policy_document.ci_ecr_push.json
}

# -----------------------------------------------------------------------------
output "ecr_repository_urls" {
  value = { for k, r in aws_ecr_repository.repos : k => r.repository_url }
}

output "ci_role_arn" {
  description = "Must equal the AWS_ROLE_ARN variable in the Week 3 repo"
  value       = aws_iam_role.ci.arn
}
