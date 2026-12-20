# EventBoard GitOps: desired state for Kubernetes

> **Who built what.** The EventBoard web app was built by a **team of 5 for a university course**.
> Splitting it into 4 services, the CI/CD pipelines, the container images, the Helm chart, the Kustomize platform
> and the GitOps setup (Argo CD) in these repos are **Saharat Thanoi's own work**.
> No measured results (speed, uptime, load) are claimed.

This repo holds **what should run** in Kubernetes. It does not hold app code.
The four service repos build the images. This repo says which image tag of which service runs in dev, uat and prod.
[Argo CD](https://argo-cd.readthedocs.io/) runs inside the cluster, watches this repo, and makes the cluster match it.

## Verified results (December 2026)

Everything below was run for real, not only written.

| What | Result |
|---|---|
| CI of 4 service repos (lint, unit tests, SonarQube Cloud, OWASP Dependency-Check, build, Trivy, SBOM, promote) | all green; one web pipeline from push to promoted tag: about 4 minutes |
| End-to-end test in CI (`e2e:compose`: whole system on docker compose, images from the registry) | smoke test + feature parity **18/18** (3 users, every feature of the original app) |
| kind cluster + Argo CD (app-of-apps, 2 ApplicationSets) | 18 apps Synced/Healthy: Traefik, metrics-server, 3 platform apps, 4 services x dev/uat/prod |
| Production approval | prod changes only by merging the merge request the CI bot opens; done for all 4 services |
| Rolling update | web "v2" pushed, dev and uat updated with no downtime, prod waited for approval |
| Rollback | `git revert` of the deploy commit put dev back to v1 in seconds, no rebuild |
| Self-heal | `kubectl scale` to 2 replicas while Git says 3: Argo CD put it back to 3 |
| Pod deleted | ReplicaSet replaced it; prod kept serving (2 replicas, PodDisruptionBudget) |
| HPA | prod web autoscales between 2 and 4 pods on CPU (metrics-server); load test: `k6 run loadtest/k6-smoke.js` (30 virtual users) |

### Problems found and fixed during the real run

- **OWASP false positive (CVSS 9.8):** Dependency-Check matched the .NET library *Npgsql 10* to the *PostgreSQL server 10* CPE. Checked the CVEs (server bugs from 2018-2019), then added a suppression with the reason written in the file, instead of turning the scan off.
- **Argo CD kept retrying an old revision:** prod first pointed at a placeholder tag, the migration Job could not pull it, and the automatic retries reused the old revision. Fixed by terminating the stuck operation and syncing the new revision. Lesson: promote a real version to prod as the first step.
- **Helm chart schema changed (Traefik chart 42):** `logs.access` was rejected and `service.type` was ignored. Moved to `accessLog` and `service.spec.type`, validated against the chart's JSON schema.
- **Kustomize patch did not match:** the Argo CD ConfigMap patch had a namespace the upstream manifest did not have yet. Removed it; reproduced and verified with the same kustomize version.
- **Flaky test script (exit 141):** `head -1` under `set -o pipefail` killed the producer with SIGPIPE. Replaced with a pipe that reads to the end.

### Links

- GitHub mirrors (read-only copies of GitLab): [gitops](https://github.com/Bat-sr/eventboard-gitops), [ci-templates](https://github.com/Bat-sr/eventboard-ci-templates), [web](https://github.com/Bat-sr/eventboard-web), [user-service](https://github.com/Bat-sr/eventboard-user-service), [event-service](https://github.com/Bat-sr/eventboard-event-service), [engagement-service](https://github.com/Bat-sr/eventboard-engagement-service)
- SonarQube Cloud: [user-service](https://sonarcloud.io/project/overview?id=Bat-sr_eventboard-user-service), [web](https://sonarcloud.io/project/overview?id=Bat-sr_eventboard-web)
- Source of truth: GitLab group `eventboard2` (private); pushes are mirrored to GitHub.

## The six repos

| Repo | What it holds |
|---|---|
| `ci-templates` | the shared GitLab CI pipeline, plus the `promote` and `odc-data` tool images |
| `gitops` (this repo) | Helm chart, per-service values, platform (PostgreSQL, NetworkPolicies), Argo CD, scripts, docs |
| `web` | the website (same pages and JavaScript as the original app), no database |
| `user-service` | users, login, tokens (`users_db`) |
| `event-service` | posts, applications, invitations, outbox (`events_db`) |
| `engagement-service` | notifications, reviews, expiry job (`engagement_db`) |

## How it works

```mermaid
flowchart LR
    Dev["Developer<br/>git push"] --> Svc["GitLab: a service repo<br/>CI pipeline (shared template)"]
    Svc -- "push image :SHA" --> Reg[("GitLab Container<br/>Registry")]
    Svc -- "commit new tag<br/>(dev, uat)" --> Gitops["GitLab: gitops<br/>this repo"]
    Svc -- "open merge request<br/>(prod)" --> Gitops

    subgraph Laptop["Laptop: kind cluster"]
        Argo["Argo CD"]
        subgraph NS["namespaces eventboard-dev / -uat / -prod"]
            Web["web"]
            Apis["user / event / engagement"]
            PG[("PostgreSQL<br/>3 databases")]
        end
        Traefik["Traefik ingress"]
    end

    Argo -- "pulls every ~3 min" --> Gitops
    Argo -- "applies" --> NS
    Reg -- "image pull" --> NS
    Traefik --> Web
    Web --> Apis
    Apis --> PG
```

Argo CD **pulls** from Git. The CI never connects to the cluster. This is needed here because a kind cluster on a laptop cannot be reached from GitLab.
See `docs/architecture.md` for the calls between the services and the login design.

### How a new version reaches production

```mermaid
sequenceDiagram
    participant D as Developer
    participant CI as GitLab CI (service repo)
    participant G as gitops repo
    participant A as Argo CD
    participant H as Human reviewer

    D->>CI: merge to main
    CI->>CI: test, scan, build, push image :SHA
    CI->>G: commit tag to apps/SERVICE/dev.yaml (direct)
    A->>G: pull change
    A->>A: roll out dev
    CI->>G: commit tag to apps/SERVICE/uat.yaml (direct)
    A->>A: roll out uat
    CI->>G: push branch promote/prod-SERVICE and open a merge request
    H->>G: review and merge (= production approval)
    A->>G: pull change
    A->>A: roll out prod
```

## What is in this repo

| Path | What |
|---|---|
| `charts/dotnet-service` | one generic chart for all four services (Deployment, Service, ConfigMap, migration Job, NetworkPolicy, optional Ingress, PVC, HPA, PDB) |
| `apps/<service>/values.yaml` | what is the same in every environment |
| `apps/<service>/{dev,uat,prod}.yaml` | image tag (written by CI), replicas, host |
| `platform/env/base` | PostgreSQL StatefulSet, database init Job, default-deny NetworkPolicy |
| `platform/env/overlays/<env>` | namespace per environment (prod has a bigger volume) |
| `argocd/bootstrap` | Argo CD install (Kustomize, pinned version), root app |
| `argocd/apps` | projects, two ApplicationSets (12 service apps, 3 platform apps), Traefik, metrics-server |
| `local/` | docker compose for the whole system, `clone-all.ps1` |
| `scripts/` | bootstrap for kind (PowerShell 7.4 and bash), validation, smoke test |
| `docs/` | architecture, feature parity checklist, runbook, demo, EKS roadmap, industry notes |

## Rules that keep it safe

- No secret is in Git. `scripts/bootstrap-kind.ps1` creates them in the cluster (random values).
- `image.tag` must be a git SHA. The chart schema rejects `latest`.
- Prod is changed only by merging a merge request.
- The three database services use different database users. A service cannot read another service's database.
- The private signing key for user tokens is mounted in user-service only.

## Checks

```bash
bash scripts/validate.sh
```

It needs yamllint, helm 3, kustomize and kubeconform. The same script runs in the GitLab pipeline of this repo.

## First steps

1. Create a group deploy token (`read_repository`, `read_registry`) in GitLab.
2. Create the cluster (PowerShell 7.4+): `.\scripts\bootstrap-kind.ps1 -RegistryUser <token user> -RegistryToken $tok`
3. Follow `../GETTING-STARTED.md` for the GitLab web UI steps, the pipelines and the checks.
