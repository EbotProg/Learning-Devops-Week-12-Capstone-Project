# Measured results

Measured 20 December 2026 on the running platform (`scripts/measure.sh`, `~/capstone-metrics.log`).
Week 10/11 figures are from those weeks' recorded runs.

| Metric                                   | Before (Weeks 9–11: eksctl + scripts + manual Helm) | After (capstone)                                         | How measured                       |
| ---------------------------------------- | --------------------------------------------------- | -------------------------------------------------------- | ---------------------------------- |
| Empty account → app live on HTTPS        | an evening across ~10 manual commands               | ≈ 20 min, 1 command                                      | `bring-up.sh` phase timers         |
| Of which: cluster + network              | ~15–20 min (eksctl)                                 | 12 min 15 s                                              | `terraform apply` phase, first run |
| Platform torn down                       | manual; blocked once by a leftover ENI              | TODO, 1 command                                          | `teardown.sh`                      |
| Pipeline: commit → scanned images in ECR | n/a                                                 | 2 min 43 s                                               | GitHub Actions run 9c7d347         |
| Pod killed → back to 2 ready             | manual restart                                      | 14 s                                                     | delete pod, wait for readyReplicas |
| Manual `kubectl scale` → reverted        | stays until noticed                                 | 2 s (Week 10: 3 s)                                       | ArgoCD selfHeal                    |
| Bad release → rolled back                | `helm rollback` by hand                             | 1 s after `git revert` (Week 10)                         | ArgoCD sync history                |
| Vulnerabilities blocked before ECR       | none scanned                                        | 60+ incl. a critical Next.js RCE (Week 11)               | Trivy gate                         |
| Re-run of unchanged code after 3 weeks   | —                                                   | 24 new findings (1 critical) blocked → fixed in 1 commit | Trivy gate, 19 Dec                 |
| Long-lived AWS keys in CI                | wildcard trust policy (Week 8 audit)                | 0 — OIDC, one repo + one branch                          | IAM trust policy                   |

**How the 20-minute figure is built:** 12 min 15 s Terraform (first, from-scratch run) + 6.5 min for
add-ons, monitoring, ArgoCD, DNS and smoke test (last full run, of which 5 min was DNS propagation)

- ~2–3 min for the ALB on a truly fresh cluster.
