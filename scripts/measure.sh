#!/usr/bin/env bash
# Measures the "after" numbers for the case study on the RUNNING platform and
# writes docs/metrics.md. Run after bring-up.sh, from CloudShell.
#   - bring-up / teardown time       (from ~/capstone-metrics.log)
#   - CI pipeline duration            (gh CLI, Week 3 repo; skipped if gh isn't logged in)
#   - pod killed -> fully recovered   (Deployment controller)
#   - manual drift -> reverted        (ArgoCD selfHeal; Week 10 measured 3 s)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
LOG=$HOME/capstone-metrics.log
NS=crud
DEPLOY=${DEPLOY:-backend}
OUT=$ROOT/docs/metrics.md

last() { grep "phase=$1 " "$LOG" 2>/dev/null | tail -1 | sed 's/.*seconds=//' || true; }
fmt()  { [ -n "$1" ] && printf '%dm %02ds' $(( $1 / 60 )) $(( $1 % 60 )) || echo "TODO"; }

UP=$(last TOTAL); TF=$(last terraform-apply); DOWN=$(last TEARDOWN)

echo "== CI duration"
CI="TODO"
if command -v gh >/dev/null && gh auth status >/dev/null 2>&1; then
  CI=$(gh run list -R EbotProg/Learning-Devops-Week-3-Docker-Deep-Dive --branch master --status success \
        --limit 10 --json createdAt,updatedAt \
      | jq '[.[] | ((.updatedAt|fromdateiso8601) - (.createdAt|fromdateiso8601))] | if length==0 then 0 else (add/length|floor) end')
  CI=$(fmt "$CI")
else
  echo "  gh not logged in: read the duration of the last 5 green runs in GitHub -> Actions instead"
fi

echo "== Pod killed -> back to full strength"
WANT=$(kubectl -n $NS get deploy $DEPLOY -o jsonpath='{.spec.replicas}')
POD=$(kubectl -n $NS get pods -l "app.kubernetes.io/component=$DEPLOY" -o name 2>/dev/null | head -1)
[ -z "$POD" ] && POD=$(kubectl -n $NS get pods -o name | grep "/$DEPLOY-" | head -1)
S=$(date +%s)
kubectl -n $NS delete "$POD" --wait=false
sleep 2
until [ "$(kubectl -n $NS get deploy $DEPLOY -o jsonpath='{.status.readyReplicas}')" = "$WANT" ]; do sleep 1; done
RECOVER=$(( $(date +%s) - S ))
echo "  ${RECOVER}s"

echo "== Manual drift -> reverted by ArgoCD"
S=$(date +%s)
kubectl -n $NS scale deploy/$DEPLOY --replicas=5 >/dev/null
until [ "$(kubectl -n $NS get deploy $DEPLOY -o jsonpath='{.spec.replicas}')" = "$WANT" ]; do sleep 1; done
DRIFT=$(( $(date +%s) - S ))
echo "  ${DRIFT}s"

cat > "$OUT" <<EOF
# Measured results

Measured $(date -u +"%Y-%m-%d %H:%M UTC") on the running platform with \`scripts/measure.sh\`.
Week 10/11 figures are from those weeks' recorded runs.

| Metric | Before (Weeks 9–11, eksctl + scripts + manual Helm) | After (capstone) | How measured |
|---|---|---|---|
| Empty account -> app live on HTTPS | TODO (your Week 9 notes) across ~10 manual commands | $(fmt "$UP"), 1 command | \`bring-up.sh\` phase timer |
| Of which: cluster + network | ~15–20 min (eksctl) | $(fmt "$TF") | \`terraform apply\` phase |
| Platform torn down | manual, hit a leftover-ENI blocker | $(fmt "$DOWN"), 1 command | \`teardown.sh\` |
| Pipeline: commit -> scanned image in ECR | n/a | $CI | GitHub Actions run duration |
| Pod killed -> back to $WANT ready | manual | ${RECOVER}s | delete pod, wait for readyReplicas |
| Manual \`kubectl scale\` -> reverted | stays until noticed | ${DRIFT}s (Week 10: 3 s) | ArgoCD selfHeal |
| Bad release -> rolled back | \`helm rollback\` by hand | 1 s after \`git revert\` (Week 10) | ArgoCD sync history |
| Vulnerabilities blocked before ECR | none scanned | 60+ incl. a critical Next.js RCE (Week 11) | Trivy gate |
| Long-lived AWS keys in CI | wildcard trust policy (Week 8 audit) | 0 — OIDC, one repo + one branch | IAM trust policy |
EOF
echo; cat "$OUT"
