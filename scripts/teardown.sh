#!/usr/bin/env bash
# Removes everything that bills by the hour. Order matters:
#   1. Delete the ArgoCD apps WITH their resources, so the Load Balancer Controller
#      deletes the ALB (an orphaned ALB keeps billing and blocks VPC deletion —
#      the Week 9 "leftover network interface" problem).
#   2. Remove the DNS alias pointing at the dead ALB.
#   3. terraform destroy the platform stack. The foundation stack (ECR, CI role) stays.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
LOG=$HOME/capstone-metrics.log
REGION=eu-north-1
HOST=${HOST:-w9.ebotprog.ink}
T0=$(date +%s)

echo "== 1. Delete ArgoCD applications and everything they created"
if kubectl get ns argocd >/dev/null 2>&1; then
  for app in $(kubectl -n argocd get applications -o name 2>/dev/null); do
    # The finalizer makes ArgoCD delete the app's resources before the app itself
    kubectl -n argocd patch "$app" --type merge \
      -p '{"metadata":{"finalizers":["resources-finalizer.argocd.argoproj.io"]}}'
    kubectl -n argocd delete "$app" --wait=true --timeout=10m
  done
fi
kubectl delete ingress --all -A --ignore-not-found --timeout=5m || true

echo "== waiting for the ALB to be deleted"
for _ in $(seq 1 30); do
  n=$(aws elbv2 describe-load-balancers --region $REGION \
        --query "length(LoadBalancers[?starts_with(LoadBalancerName, 'k8s-crud')])" --output text)
  [ "$n" = "0" ] && break
  echo "  $n ALB(s) still there..."; sleep 10
done

echo "== 2. Remove the DNS alias for $HOST"
APEX=$(echo "$HOST" | awk -F. '{print $(NF-1)"."$NF}')
ZONE_ID=$(aws route53 list-hosted-zones-by-name --dns-name "$APEX" \
  --query "HostedZones[?Name=='$APEX.'].Id" --output text | sed 's|/hostedzone/||')
REC=$(aws route53 list-resource-record-sets --hosted-zone-id "$ZONE_ID" \
  --query "ResourceRecordSets[?Name=='$HOST.' && Type=='A'] | [0]" --output json)
if [ "$REC" != "null" ]; then
  aws route53 change-resource-record-sets --hosted-zone-id "$ZONE_ID" \
    --change-batch "{\"Changes\":[{\"Action\":\"DELETE\",\"ResourceRecordSet\":$REC}]}" >/dev/null
  echo "  deleted"
fi

echo "== 3. terraform destroy (platform stack only)"
cd "$ROOT/infra/platform"
terraform init -input=false >/dev/null
terraform destroy -input=false -auto-approve

TOTAL=$(( $(date +%s) - T0 ))
echo "$(date -u +%Y%m%dT%H%M%SZ) phase=TEARDOWN seconds=$TOTAL" >> "$LOG"
echo
echo "Torn down in $((TOTAL / 60)) min. Double-check the console:"
echo "  EC2 -> Load Balancers (none named k8s-crud-*), EC2 -> Volumes (no 'available' EBS volumes),"
echo "  VPC -> NAT gateways (none for capstone-vpc)."
