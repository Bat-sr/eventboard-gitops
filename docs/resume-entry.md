# Resume entry (draft)

Use only what you really did and measured. The original app is a team project. Say so.

**EventBoard Microservices Platform** (GitLab CI/CD, Argo CD, Helm, Kustomize, Kubernetes) | personal DevOps work on a 5-person team web app

- Split a monolithic ASP.NET Core app into 4 services (web, user, event, engagement) with one PostgreSQL database per service, JWT authentication between them, and a transactional outbox for notifications.
- Wrote one shared GitLab CI template used by all 4 service repos: unit tests, SonarQube Cloud, OWASP Dependency-Check, multi-stage non-root Docker images tagged by commit SHA, a Trivy scan gate and a CycloneDX SBOM. Promotion to dev and uat is automatic; prod is promoted through a reviewed merge request per service.
- Built one generic Helm chart and Argo CD ApplicationSets that deploy the 4 services to dev, uat and prod on Kubernetes (kind) with sync waves, migration Jobs, probes, resource limits, NetworkPolicies and Pod Security labels.
- Documented a path to Amazon EKS (Terraform, ALB, ECR, External Secrets). Not built yet.

## Numbers (add only after you measure them)

Do not put numbers on the resume until you have them from a real run. Good ones to measure:

| What | How | Your result |
|---|---|---|
| Pipeline duration of one service (merge to image pushed) | GitLab pipeline page | (fill in after your run) |
| Time from merge to the new version running in dev | Pipeline end time to `curl /version` shows the new SHA | (fill in after your run) |
| Time Argo CD takes to revert a manual change | Demo scenario 4 | (fill in after your run) |

## Interview notes

- "The CI never touches the cluster. Argo CD pulls from Git." Why: the cluster is on a laptop, and pull-based deploys are safer (no cluster credentials in CI).
- "Prod needs a merge request per service." Why: the free GitLab tier has no protected-environment approvals, so the merge request is the approval and the audit log.
- "Migrations run as a Job per service." Why: several replicas that all migrate would race, and a failing Job blocks the rollout in a visible way.
- "Notifications use an outbox, not a message broker." Why: there is one asynchronous flow, and the outbox gives at-least-once delivery with the database we already run.
- "Only user-service can create user tokens." Why: the other services only get the public key.
- Say what you did not do: no secrets manager, no image signing, no egress policy, no mesh, single-node kind, no EKS yet. See `industry-notes.md`.
