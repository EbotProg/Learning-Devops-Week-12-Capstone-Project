#!/usr/bin/env bash
# =============================================================================
# One command: empty AWS account (+ foundation stack) -> the full platform,
# serving https://w9.ebotprog.ink with GitOps and monitoring.
#
# Replaces the Week 9-11 manual sequence:
#   eksctl create cluster -> platform-install.sh -> nat-ip.sh -> helm install crud
#   -> dns-alias.sh -> ArgoCD install -> crud-prod.yaml -> monitoring helm install
#
# Run in AWS CloudShell (eu-north-1). Each phase is timed into ~/capstone-metrics.log.
#
# Env vars (optional):
#   W9_DIR       path to your Week 9 repo clone        (default: ~/w9)
#   MON_SECRETS  git-ignored Alertmanager/Discord file (default: $W9_DIR/monitoring/monitoring-secrets.yaml)
#   SKIP_ATLAS_PAUSE=1  don't stop for the Atlas allow-list step
# =============================================================================
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
W9_DIR=${W9_DIR:-$HOME/w9}
MON_SECRETS=${MON_SECRETS:-$W9_DIR/monitoring/monitoring-secrets.yaml}
LOG=$HOME/capstone-metrics.log
RUN_ID=$(date -u +%Y%m%dT%H%M%SZ)

T0=$(date +%s); TP=$T0
phase() { # phase <name>: records how long the PREVIOUS phase took
  local now; now=$(date +%s)
  [ -n "${CUR:-}" ] && echo "$RUN_ID phase=$CUR seconds=$((now - TP))" >> "$LOG"
  CUR=$1; TP=$now
  echo; echo "==================== $1 ===================="
}

for t in aws terraform kubectl helm jq; do
  command -v $t >/dev/null || { echo "missing: $t (run scripts/setup-cloudshell.sh)"; exit 1; }
done
[ -f "$W9_DIR/argocd/crud-prod.yaml" ] || {
  echo "Week 9 repo not found at $W9_DIR"
  echo "  git clone https://github.com/EbotProg/Learning-Devops-Week-9-Kubernetes-Fundamentals-and-Amazon-EKS.git ~/w9"
  exit 1; }

# -----------------------------------------------------------------------------
phase terraform-apply
cd "$ROOT/infra/platform"
terraform init -input=false
terraform apply -input=false -auto-approve
CLUSTER=$(terraform output -raw cluster_name)
REGION=$(terraform output -raw region)
VPC_ID=$(terraform output -raw vpc_id)
NAT_IP=$(terraform output -raw nat_public_ip)
LBC_ROLE=$(terraform output -raw lbc_role_arn)
ESO_ROLE=$(terraform output -raw eso_role_arn)

phase kubeconfig
aws eks update-kubeconfig --region "$REGION" --name "$CLUSTER"
kubectl wait --for=condition=Ready nodes --all --timeout=300s
kubectl get nodes -o wide

# -----------------------------------------------------------------------------
phase platform-addons
helm repo add eks https://aws.github.io/eks-charts >/dev/null
helm repo add external-secrets https://charts.external-secrets.io >/dev/null
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts >/dev/null
helm repo update >/dev/null

# Difference from Week 9: Helm now CREATES the ServiceAccounts and annotates them
# with the IRSA roles Terraform made (eksctl used to create the SAs itself).
helm upgrade --install aws-load-balancer-controller eks/aws-load-balancer-controller -n kube-system \
  --set clusterName="$CLUSTER" --set region="$REGION" --set vpcId="$VPC_ID" \
  --set serviceAccount.create=true --set serviceAccount.name=aws-load-balancer-controller \
  --set serviceAccount.annotations."eks\.amazonaws\.com/role-arn"="$LBC_ROLE" \
  --wait --timeout 10m

helm upgrade --install external-secrets external-secrets/external-secrets -n external-secrets --create-namespace \
  --set serviceAccount.create=true --set serviceAccount.name=external-secrets \
  --set serviceAccount.annotations."eks\.amazonaws\.com/role-arn"="$ESO_ROLE" \
  --wait --timeout 10m

# A helm upgrade regenerates the LBC webhook certificate; running pods keep the old one until restarted.
kubectl -n kube-system rollout restart deploy/aws-load-balancer-controller
kubectl -n kube-system rollout status deploy/aws-load-balancer-controller --timeout=180s

kubectl apply -f "$W9_DIR/eks/cluster-secret-store.yaml"
kubectl wait --for=condition=Ready clustersecretstore --all --timeout=120s

# -----------------------------------------------------------------------------
phase monitoring
MON_ARGS=(-f "$W9_DIR/monitoring/monitoring-values.yaml")
if [ -f "$MON_SECRETS" ]; then
  MON_ARGS+=(-f "$MON_SECRETS")
else
  echo "WARNING: $MON_SECRETS not found -> alerts won't reach Discord (dashboards still work)"
fi
helm upgrade --install monitoring prometheus-community/kube-prometheus-stack -n monitoring --create-namespace \
  "${MON_ARGS[@]}" --wait --timeout 10m

# Any plain Kubernetes manifests in monitoring/ (PrometheusRules, dashboard ConfigMaps).
# Helm values files have no top-level apiVersion, so they're skipped.
kubectl create namespace crud --dry-run=client -o yaml | kubectl apply -f -
# Week 11 NetworkPolicy template: fill in this VPC's public subnets (where the ALB lives).
# Only 2 AZs now, so slot 3 reuses subnet 1 (a duplicate entry is harmless).
PUB=($(aws ec2 describe-subnets --region "$REGION" \
  --filters Name=vpc-id,Values="$VPC_ID" Name=tag:kubernetes.io/role/elb,Values=1 \
  --query 'Subnets[].CidrBlock' --output text))
for f in "$W9_DIR"/monitoring/*.yaml; do
  case "$f" in *values*|*secret*) continue ;; esac
  if grep -q "^apiVersion:" "$f"; then
    sed -e "s#PUBLIC_SUBNET_CIDR_1#${PUB[0]}#g" \
        -e "s#PUBLIC_SUBNET_CIDR_2#${PUB[1]}#g" \
        -e "s#PUBLIC_SUBNET_CIDR_3#${PUB[0]}#g" "$f" | kubectl apply -f -
  fi
done

# -----------------------------------------------------------------------------
phase atlas-allowlist
echo "New NAT public IP: $NAT_IP"
echo "Add it in Atlas -> Network Access -> Add IP Address (and remove the old one)."
if [ "${SKIP_ATLAS_PAUSE:-0}" != "1" ]; then
  read -rp "Press Enter once Atlas shows it as Active... " _
fi

# -----------------------------------------------------------------------------
phase argocd
kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f -
kubectl apply -n argocd --server-side --force-conflicts \
  -f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml
kubectl -n argocd rollout status deploy/argocd-server --timeout=300s
kubectl -n argocd rollout status deploy/argocd-repo-server --timeout=300s

APP=$(kubectl apply -f "$W9_DIR/argocd/crud-prod.yaml" -o name)   # e.g. application.argoproj.io/crud-prod
echo "registered $APP — waiting for Synced + Healthy (ALB creation takes 2-3 min)"
kubectl -n argocd wait "$APP" --for=jsonpath='{.status.sync.status}'=Synced --timeout=600s
kubectl -n argocd wait "$APP" --for=jsonpath='{.status.health.status}'=Healthy --timeout=900s

# -----------------------------------------------------------------------------
phase dns
HOST=$(kubectl get ingress -n crud -o jsonpath='{.items[0].spec.rules[0].host}')
until ALB=$(kubectl get ingress -n crud -o jsonpath='{.items[0].status.loadBalancer.ingress[0].hostname}') && [ -n "$ALB" ]; do
  echo "waiting for ALB address..."; sleep 10
done
ALB_ZONE=$(aws elbv2 describe-load-balancers --region "$REGION" \
  --query "LoadBalancers[?DNSName=='$ALB'].CanonicalHostedZoneId" --output text)
APEX=$(echo "$HOST" | awk -F. '{print $(NF-1)"."$NF}')
ZONE_ID=$(aws route53 list-hosted-zones-by-name --dns-name "$APEX" \
  --query "HostedZones[?Name=='$APEX.'].Id" --output text | sed 's|/hostedzone/||')

aws route53 change-resource-record-sets --hosted-zone-id "$ZONE_ID" --change-batch "$(cat <<EOF
{"Changes":[{"Action":"UPSERT","ResourceRecordSet":{"Name":"$HOST","Type":"A",
 "AliasTarget":{"HostedZoneId":"$ALB_ZONE","DNSName":"dualstack.$ALB","EvaluateTargetHealth":false}}}]}
EOF
)" >/dev/null
echo "$HOST -> $ALB"

phase smoke-test
for _ in $(seq 1 30); do
  if curl -sf "https://$HOST/parse/health" >/dev/null; then break; fi
  echo "waiting for https://$HOST (DNS + target health)..."; sleep 10
done
curl -sI "https://$HOST/" | head -1
curl -s  "https://$HOST/parse/health"; echo

phase finished
TOTAL=$(( $(date +%s) - T0 ))
echo "$RUN_ID phase=TOTAL seconds=$TOTAL" >> "$LOG"
echo
echo "Platform up in $((TOTAL / 60)) min $((TOTAL % 60)) s  ->  https://$HOST"
echo "Timings: $LOG"
