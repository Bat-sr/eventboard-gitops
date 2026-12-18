# Industry notes: what is different in a company

Each topic says what this project does **here**, and what a company would do.
Written in simple English so you can explain it in an interview.

## Secrets

- **Here:** the bootstrap script creates the Kubernetes Secrets (three database passwords, the Postgres admin password, the JWT key pair and the internal service key) with random values. Nothing secret is in Git. The chart only names the secrets.
- **In companies:** the real secret lives in a secrets manager (HashiCorp Vault, AWS Secrets Manager, Google Secret Manager). **External Secrets Operator** copies it into the cluster. Other options: **Sealed Secrets** (encrypted secret stored in Git; you must back up the controller key) or **SOPS** (encrypted files in Git).
- Why not here: kind clusters are rebuilt often, and a new cluster would have a new Sealed Secrets key.

## Progressive delivery

- **Here:** a normal rolling update (`maxUnavailable: 0`).
- **In companies:** **Argo Rollouts** does canary or blue-green releases. It sends 5% of traffic to the new version and checks metrics (error rate, latency). If they are bad, it rolls back by itself.

## Promotion tools

- **Here:** a shell script (`promote.sh` in the ci-templates tool image) edits `image.tag` with `yq` and commits it.
- **In companies:** **Kargo** models "freight" moving through stages. **Renovate** or **Updatecli** open update pull requests. **Argo CD Image Updater** watches the registry. All of them replace a hand-written script.

## Supply chain

- **Here:** the image is scanned with Trivy (fail on fixable CRITICAL), and a CycloneDX SBOM is saved as a CI artifact. Tools are pinned to exact versions.
- **In companies:** images are **signed** with cosign, and the cluster **verifies** the signature (Kyverno or the Sigstore policy-controller) before it runs the image. **SLSA provenance** and buildx attestations prove where and how an image was built. Images and CI tools are **pinned by digest**, not by tag, because tags can be changed.
- **A real example:** in March 2026 the Trivy project was compromised. Trivy binary v0.69.4 and Docker Hub images v0.69.5 and v0.69.6 were malicious, and most `trivy-action` tags were hijacked ([advisory GHSA-69fq-xp46-6x23](https://github.com/aquasecurity/trivy/security/advisories/GHSA-69fq-xp46-6x23)). Anyone who used a tag like `latest` could run bad code in CI. Images pinned by digest were not affected. That is why this repo pins Trivy to 0.69.3 and asks you to add the digest.

## Policy engines

- **Here:** Pod Security labels and a Helm values schema.
- **In companies:** **Kyverno** or **OPA Gatekeeper** enforce rules for the whole cluster: no `latest` tag, only trusted registries, required labels, resource limits.

## Ingress and Gateway API

- **Here:** a plain `Ingress` with **Traefik**. The popular ingress-nginx project was retired in March 2026 ([Kubernetes blog](https://www.kubernetes.io/blog/2025/11/11/ingress-nginx-retirement/)), so it is no longer a good choice for new work.
- **In companies:** teams move to the **Gateway API** (`Gateway` and `HTTPRoute`), which is the successor of `Ingress`. Traefik, Envoy Gateway, Istio and cloud load balancers support it.

## Databases

- **Here:** one Postgres pod in a StatefulSet per environment, with one database and one database user per service. It is fine for learning. It has no backups and no failover.
- **In companies:** a managed database (AWS RDS, Cloud SQL) or an operator like **CloudNativePG** (replicas, backups, point-in-time recovery).
- **Migrations:** EF migrations only go forward, so rolling back an image does not roll back the schema. Companies use **expand/contract**: first add the new column (expand), deploy code that works with both, later remove the old column (contract). Then every version is compatible with the database around it.

## Multi-cluster

- **Here:** one kind cluster, three namespaces (dev, uat, prod).
- **In companies:** separate clusters for prod and non-prod. One Argo CD manages many clusters, and the ApplicationSet **cluster generator** creates one app per cluster.

## Observability

- **Here:** `kubectl logs`, Traefik access logs, the Argo CD UI.
- **In companies:** metrics (Prometheus, Grafana), logs (Loki or a cloud service), traces (**OpenTelemetry**), alerts, and **SLOs** (for example "99.9% of requests succeed"). See my [cloud-k8s-platform](https://github.com/Bat-sr/cloud-k8s-platform) project for a related setup.

## GitLab Premium features

This repo works on the free tier. These features need Premium or Ultimate:

- **Protected environments with deployment approvals.** Here a merge request is the approval instead.
- **Immutable container tags** for the registry.
- **Merge request approval rules** (for example, 2 approvals for prod).
- **Project access tokens** (here a write-enabled deploy key is used instead).

## Runners

- **Here:** GitLab shared runners, or a Docker runner on the laptop.
- **In companies:** autoscaling runners on Kubernetes (the GitLab Runner operator). Each job runs in a fresh pod.

## Images

- **Here:** the normal `aspnet` image. It has tzdata and ICU, which the app needs (`TZ=Asia/Bangkok`, `en-US`).
- **In companies:** **chiseled** or distroless .NET images. They have no shell and no package manager, so there is less to attack. They need more care (time zone data, globalization settings).

## Network

- **Here:** NetworkPolicies for incoming traffic only. Egress (outgoing traffic) is not restricted, because DNS makes the rules longer.
- **In companies:** default-deny **egress** with explicit allows (DNS, the database, specific external hosts). A **service mesh** (Istio, Linkerd) adds mTLS between all services.

## Background jobs in many replicas

- The ExpiryChecker (engagement-service) can run in several pods. The update it triggers is idempotent (it only touches posts that are still `Open`), so a double run does no harm. In companies this would use leader election or a Kubernetes **CronJob**.
- The outbox dispatcher (event-service) takes rows with `FOR UPDATE SKIP LOCKED`, so two pods do not send the same row at the same time. Delivery is still "at least once": the receiver ignores a repeated `SourceKey`.

## Microservices: why this split, and what it costs

- **Here:** four services, one database server, one database per service, a transactional outbox for the one asynchronous flow, no message broker.
- **In companies:** a broker (Kafka, RabbitMQ, SQS) when many consumers need the same events, tracing (OpenTelemetry) to follow one request across services, and contract tests so one team cannot break another.
- **Honest cost:** more moving parts, more network calls, and no cross-service database transaction. A monolith is often the better start. This split is for learning and for showing the pipeline, not a claim that EventBoard needed it.

## Service-to-service security

- **Here:** user tokens are signed with RS256 (private key only in user-service). Calls between services use a short-lived HS256 token from a shared secret, and NetworkPolicies limit who can call whom.
- **In companies:** a service mesh (Istio, Linkerd) gives mTLS and identity per workload (SPIFFE), so no shared secret is needed.
