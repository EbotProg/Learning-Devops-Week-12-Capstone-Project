#!/usr/bin/env bash
# Adopts the resources ci-aws-setup.sh created in Week 11 into Terraform state,
# so `terraform apply` manages them instead of failing with "already exists".
# Safe to re-run: skips anything already in state or not present in AWS.
set -euo pipefail
cd "$(dirname "$0")/../infra/foundation"

REGION=eu-north-1
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
ROLE=github-actions-week11-ecr-push
PROVIDER_ARN="arn:aws:iam::${ACCOUNT}:oidc-provider/token.actions.githubusercontent.com"

terraform init -input=false

in_state() { grep -qxF "$1" <<< "$(terraform state list 2>/dev/null || true)"; }

adopt() { # adopt <terraform address> <import id> <aws check command...>
  local addr=$1 id=$2; shift 2
  if in_state "$addr"; then
    echo "already managed: $addr"
  elif "$@" >/dev/null 2>&1; then
    echo "importing: $addr  <-  $id"
    terraform import -input=false "$addr" "$id"
  else
    echo "not in AWS (Terraform will create it): $addr"
  fi
}

for r in crud-nextjs-frontend crud-parse-server-backend; do
  adopt "aws_ecr_repository.repos[\"$r\"]" "$r" \
    aws ecr describe-repositories --region $REGION --repository-names "$r"
done

adopt aws_iam_openid_connect_provider.github "$PROVIDER_ARN" \
  aws iam get-open-id-connect-provider --open-id-connect-provider-arn "$PROVIDER_ARN"

adopt aws_iam_role.ci "$ROLE" \
  aws iam get-role --role-name "$ROLE"

echo
echo "== Policies currently on $ROLE (from Week 11):"
aws iam list-role-policies --role-name "$ROLE" --query PolicyNames --output text 2>/dev/null || true
aws iam list-attached-role-policies --role-name "$ROLE" --query 'AttachedPolicies[].PolicyName' --output text 2>/dev/null || true
echo "After 'terraform apply' adds 'ecr-push-terraform', remove the old Week 11 policy so"
echo "permissions live in exactly one place (see README, step 2)."
echo
echo "Next: terraform plan   (expect: changes to tags + new lifecycle policies + ecr-push-terraform, NO replacements)"
