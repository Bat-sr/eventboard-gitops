# Runbook

Format: **symptom**, **check**, **fix**. Replace `eventboard-dev` with the namespace you are looking at, and `user-service` with the service.

## Pods show ImagePullBackOff

- **Check:** `kubectl -n eventboard-dev describe pod -l app.kubernetes.io/name=user-service` and read the Events at the bottom.
- **Cause 1: the tag was not pushed yet.** The placeholder tag `0000000` does not exist. Run a pipeline on `main` in the service repo. CI replaces the tag. (Prod stays on `0000000` until its merge request is merged.)
- **Cause 2: the registry is private.** Create a group deploy token (scopes `read_repository`, `read_registry`) and run `pwsh .\scripts\bootstrap-kind.ps1 -RegistryUser <user> -RegistryToken <token>`. It creates the `gitlab-registry` secret in all three namespaces and the Argo CD repository credentials.
- **Cause 3: wrong group in the image name.** Check `image.repository` in `apps/<service>/values.yaml`. Run `scripts/set-gitlab-group.ps1` again if it still says `eventboard2`.

## CreateContainerConfigError

- **Check:** `kubectl -n eventboard-dev describe pod <pod>`. It says `secret "users-db" not found` (or `jwt-user-keys`, `jwt-internal`).
- **Fix:** a secret is missing. Run `pwsh .\scripts\bootstrap-kind.ps1` again. It only creates missing secrets.

## A migrate Job failed

- **Check:** `kubectl -n eventboard-dev get jobs` and `kubectl -n eventboard-dev logs job/user-service-migrate`.
- **The init container waits forever (`waiting for users_db`):** the platform init Job has not created the role and database yet, or the password in the secret does not match. Check `kubectl -n eventboard-dev logs job/postgres-init` and that the `platform-dev` Argo CD app is Healthy.
- **`PendingModelChangesWarning`:** the EF model and the migrations do not match. Run the manual job `ef:scaffold` (or `dotnet ef migrations add <Name>` on your laptop), commit, and let the pipeline run. The unit test `Model_has_no_pending_changes` should have caught this in CI.
- **No tables created and no error:** the `Migrations/` folder was never committed. See troubleshooting.
- After a fix, trigger a new sync in the Argo CD UI (the Job is re-created on every sync).

## Postgres: password authentication failed

- **Cause:** a secret (`users-db`, `events-db`, `engagement-db`, `postgres-admin`) was deleted and created again with a new password. The init Job fixes the three service passwords on every sync (it runs `ALTER ROLE`), but the admin password is fixed in the data volume.
- **Fix for a service password:** sync the `platform-<env>` app again. The init Job sets the password from the secret.
- **Fix for the admin password, dev only:** delete the data and start again. **This deletes all three databases.**
  ```powershell
  kubectl -n eventboard-dev delete statefulset postgres
  kubectl -n eventboard-dev delete pvc data-postgres-0
  ```
  Argo CD creates the StatefulSet again with the new password.
- **Anywhere else:** restore the old secret. Never delete the volume of uat or prod to fix a password.

## Postgres pod cannot write its volume (permission denied)

- **Cause:** Postgres runs as user 70. The kind storage class normally makes the folder writable, but your setup may not.
- **Fix:** use another storage class, or add an init container that runs `chown 70:70` on the data folder. That init container runs as root, so it needs a Pod Security exception (the namespace is `baseline`, which allows it, but `restricted` would not).

## Readiness returns 503 (pod is Running but not Ready)

- **Check:** `kubectl -n eventboard-dev get pods`. `READY 0/1`. Test `/healthz/ready`.
- **Cause (API services):** the service cannot reach its own database. This is on purpose. Readiness takes the pod out of the Service. Liveness does not restart it.
- **Fix:** check Postgres: `kubectl -n eventboard-dev get pods -l app.kubernetes.io/name=postgres`. Check the NetworkPolicy and the secret.

## A page shows "503" or JSON says "Service temporarily unavailable"

- **Cause:** the web could not reach one API (down, restarting, or blocked by a NetworkPolicy).
- **Check:** `kubectl -n eventboard-dev get pods`, then `kubectl -n eventboard-dev logs deploy/web`.
- **NetworkPolicy:** each API lists the callers it accepts in `networkPolicy.allowFromApps` (`apps/<service>/values.yaml`). A missing name gives a timeout, not an error message.

## Notifications do not arrive

- **Check:** `kubectl -n eventboard-dev logs deploy/event-service | grep -i outbox` and `kubectl -n eventboard-dev logs deploy/engagement-service`.
- **Cause:** engagement-service is down or unreachable. The outbox keeps the messages and retries every 2 seconds, so they arrive when it is back. Rows that stay unsent show an error in `OutboxMessages.LastError`.

## Users are logged out after a few minutes

- **Cause 1:** the user token cannot be renewed. user-service must be reachable by the web, and the `jwt-user-keys` secret must not change (a new key pair invalidates every token).
- **Cause 2:** the web key ring was lost (see the next entry).

## Login cookie errors after a pod restart

- **Cause:** the ASP.NET DataProtection key ring was lost, so old cookies cannot be read.
- **Check:** `kubectl -n eventboard-dev get pvc web-dataprotection` should be `Bound`, and the pod should mount `/app/keys`.
- **Fix:** users just log in again. Make sure `dataProtection.persistence.enabled` is true for the web.
- **Limit:** a ReadWriteOnce volume shared by several replicas only works on a single-node cluster like kind. On many nodes, store the keys in the database, Redis or blob storage. Prod runs 2 web replicas on the one kind node, which is fine here.

## Argo CD app is OutOfSync again and again

- **HPA and replicas:** the prod web Deployment has no `replicas` field on purpose, because the HPA owns it. If someone adds `replicas` for it, Argo CD and the HPA fight.
- **Server-side apply diff:** look at the diff in the UI. A field set by a controller (not by Git) can show up. Fix the chart so it sets the field, or add `ignoreDifferences` for it.

## Argo CD app is Progressing forever on Ingress

- **Cause:** kind has no load balancer, so the Ingress never gets an address.
- **Fix:** `argocd/bootstrap/kustomization.yaml` applies a custom health check (`argocd-cm-patch.yaml`). If you installed Argo CD another way, apply that patch.

## A promote job cannot push to the gitops repo

- **Check:** the job log shows `failed after 8 attempts` and the hint.
- **Cause 1 (most common):** the deploy key is not allowed to push to the protected branch. In the gitops repo: Settings, Repository, Protected branches, `main`, add the deploy key to **Allowed to push and merge**.
- **Cause 2:** the deploy key has no write permission. Tick **Grant write permissions to this key**.
- **Cause 3:** `GITOPS_DEPLOY_KEY_B64` is not set, or is Protected while the branch is not protected. Check Settings, CI/CD, Variables on the group.
- **Cause 4:** `GITOPS_PROJECT_PATH` is wrong. It defaults to `<group>/gitops`.
- **Cause 5:** the job cannot pull `promote:1`. Run the ci-templates pipeline, and check its job token allowlist.

## Four promotions at the same time

- The jobs push to the same branch, so one can be rejected. `promote.sh` fetches, resets to the new `main`, applies its own change and retries (up to 8 times, with a random wait). Each service edits its own file, so there is no merge conflict.

## Port 80 is busy on Windows

- **Check:** `netstat -ano | findstr ":80 "` to find the process id.
- **Fix:** stop that program (often IIS or another web server), or change `hostPort: 80` to `8088` in `kind/kind-config.yaml`, recreate the cluster, and add `:8088` to every URL.

## Reset the Argo CD admin password

Idea (from the Argo CD docs): remove the stored admin password, restart the server, and Argo CD creates a new initial password. Not tested in this repo, so check the Argo CD docs if a step fails.

```powershell
kubectl -n argocd delete secret argocd-initial-admin-secret --ignore-not-found
Set-Content -Path "$env:TEMP\argo-reset.json" -Value '{"data":{"admin.password":null,"admin.passwordMtime":null}}' -Encoding ascii
kubectl -n argocd patch secret argocd-secret --type merge --patch-file "$env:TEMP\argo-reset.json"
kubectl -n argocd rollout restart deploy/argocd-server
kubectl -n argocd rollout status deploy/argocd-server
[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String((kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}')))
```

If this does not work, do a full reset (last entry).

## Pods cannot be created: violates PodSecurity

- **Cause:** the namespace is set to `restricted` and a pod does not meet it.
- **Check:** the error text names the missing setting.
- **Fix:** set the missing field in the chart (the service and migration pods already meet `restricted`; Postgres is checked at `baseline` enforce and `restricted` warn).

## The laptop runs out of memory

- 3 environments x 4 services plus 3 PostgreSQL pods is a lot for a laptop. Give Docker Desktop 6 to 8 GB.
- To use less: remove `uat` from the list in `argocd/apps/services-appset.yaml` and `platform-env-appset.yaml` (and the namespace loop in the bootstrap script), push, and delete the uat applications.

## Full reset

This deletes **all data** in the cluster (databases, Argo CD state).

```powershell
.\scripts\destroy-kind.ps1
pwsh .\scripts\bootstrap-kind.ps1
```

Argo CD then deploys everything again from Git.
