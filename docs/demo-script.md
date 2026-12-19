# Demo video script (target: 4–5 minutes)

## Before recording

1. Run `scripts/bring-up.sh` (record it with Win + Alt + R, or screenshot the final
   "Platform up in …" line; you'll show it sped up).
2. Leave some traffic running so the graphs move. Open the site and create/edit a few records, or:
   ```bash
   for i in $(seq 1 300); do curl -s -o /dev/null https://w9.ebotprog.ink/parse/health; sleep 0.5; done
   ```
3. On your PC, in separate PowerShell windows (keep-alive loops as in Week 11):
   ```powershell
   while ($true) { kubectl -n argocd port-forward svc/argocd-server 8081:443; Start-Sleep 1 }
   while ($true) { kubectl -n monitoring port-forward svc/monitoring-grafana 3000:80; Start-Sleep 1 }
   ```
4. Tabs in order: capstone README · architecture diagram · `infra/platform/main.tf` · Week 3
   Actions page · ECR · Week 9 `values-prod.yaml` · ArgoCD · https://w9.ebotprog.ink · Grafana ·
   Discord channel · `docs/metrics.md`.
5. Font size 18+ in terminals and the editor. 1080p.

## Script

| Time | Show | Say (in your own words) |
|---|---|---|
| 0:00–0:20 | README | "I'm Ebot. This is my DevOps capstone: one command takes an empty AWS account to a secure, monitored app on EKS. Three repos: infrastructure, app + CI, and GitOps." |
| 0:20–1:00 | Architecture diagram | Walk left to right. **Key decision:** "CI never touches the cluster. It pushes a scanned image; a Git commit decides what runs." |
| 1:00–1:40 | `infra/platform/main.tf`, then the bring-up recording sped up | Two stacks (foundation stays, platform is per session). Free-plan instance type. Single NAT trade-off. "This replaced eksctl and four scripts. It came up in [[X]] min." |
| 1:40–2:30 | Make a small visible change in the frontend → push → Actions run | "Both images are built, then Trivy scans them. A HIGH or CRITICAL finding stops everything. This gate blocked 60+ vulnerabilities, including a critical Next.js RCE. Then it pushes to ECR through OIDC: no AWS keys in GitHub." Show the SHA-tagged image in ECR. |
| 2:30–3:10 | Edit `values-prod.yaml` tags → commit → ArgoCD | "Releasing is a commit." Show OutOfSync → Syncing → Healthy, then reload the site and show the change. |
| 3:10–3:40 | Terminal: `kubectl -n crud scale deploy/backend --replicas=5` and watch | "A manual change gets reverted by ArgoCD in about 3 seconds." Optional: `git revert` the release and show the rollback. |
| 3:40–4:20 | Grafana dashboard → Discord | Request rate, error rate, p95 latency. Show a Week 11 alert in Discord (or trigger `/debug/fail` if enabled). |
| 4:20–4:45 | `docs/metrics.md` | Read 3 before/after numbers. "Next: automatic tag promotion, staging + prod, signed images." Repo link. |

## After recording

```bash
bash scripts/teardown.sh
```
Then check the console: no `k8s-crud-*` load balancers, no NAT gateway, no `available` EBS volumes.
