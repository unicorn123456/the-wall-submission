# The Wall — OKD 4.22 submission

## 1. Student, project, Route and repository

- **Student:** Ikbal Ismail
- **OKD user:** `ikbal.ismail@lerniastudent.se`
- **OKD project:** `student-ikbal-ismail-lerniastudent-se`
- **Route:** https://wall-web-student-ikbal-ismail-lerniastudent-se.apps.okd.cloud2.se
- **Git repository:** https://github.com/unicorn123456/the-wall-submission
- **Quay namespace:** `ikbal_ismail95`

Final observed state on 2026-12-22:

- `wall-web`: two Ready Pods, image tag `v2`
- `wall-db`: one Ready Pod
- `wall-db-data`: Bound, 1 GiB, ReadWriteOnce
- HPA: minimum 2, maximum 3, currently 2 replicas
- Route: edge TLS with HTTP-to-HTTPS redirect

## 2. Upstream source and my changes

**Upstream repository:**

https://github.com/jonasbjork/the-wall

**Upstream commit:**

```text
caa199b60b0218675bc2156f0dff00131d464512
```

My work consists of container packaging, configuration, deployment manifests, operation and verification. The message API and database behaviour were preserved.

My changes include:

- `app/Containerfile`: Python 3.11 image, pinned Python dependencies, `libpq5`, non-root USER instruction and Gunicorn startup through `start.sh`.
- `app/start.sh`: runs `initialize()` before starting Gunicorn. This is necessary because Gunicorn imports `app:app` and therefore does not execute the `if __name__ == "__main__"` block.
- Gunicorn configuration: two `gthread` workers, two threads per worker, bound to `0.0.0.0:8080`.
- v2 HTML changes:
  - `<title>The Wall v2 | OKD Lab</title>`
  - `<h1>THE WALL_ v2</h1>`
- The v1 build uses the same submitted source with only those two version markers reverted.
- Deployments, Services, Route, NetworkPolicy, HPA, ConfigMap, PVC template and Secret template.
- Runbook, incident log, verification protocol, evidence and project report.

The exact v1/v2 source difference is saved in:

```text
tester/bevis/v1-v2-source.diff
```

### Startup behaviour

`initialize()` calls `CREATE TABLE IF NOT EXISTS messages`. It retries 30 times. Each attempt can wait for the three-second connection timeout and then sleeps for two seconds, so the application can take approximately 150 seconds before giving up, excluding additional processing time.

The web startup probe allows 360 seconds. Liveness uses `/health`, while readiness uses `/`, which performs a real SQL query against `messages`.

## 3. Image, database and dependency versions

| Component | Version/reference |
|---|---|
| Web base image | `python:3.11-slim-bookworm` |
| Observed Python | 3.11.18, x86_64 |
| Flask | 3.0.0 |
| psycopg | 3.1.18 |
| Gunicorn | 21.2.0 |
| Web v1 | `quay.io/ikbal_ismail95/the-wall:v1` |
| Web v2 | `quay.io/ikbal_ismail95/the-wall:v2` |
| Database | `quay.io/kurs/postgresql:2026-10-29` |
| Observed PostgreSQL | 16.15 |
| Database data directory | `/var/lib/postgresql/data/pgdata` |
| PVC mount | `/var/lib/postgresql/data` |

Local build IDs from this run:

- v1: `d44ee6e1e083`
- v2: `a11f44fcc3b0`

Rebuilding can produce different IDs. The observed running v2 image digest was:

```text
quay.io/ikbal_ismail95/the-wall@sha256:98acc18729b1813445dc19db5de2ee6a493351d1e717204f061977b2b72e55c2
```

The observed database image digest was:

```text
quay.io/kurs/postgresql@sha256:5e1750934d4de30c9718f358e4913e98fa2024c3a86de88e972ba5d5b640d82f
```

**Registry visibility:** confirm that `ikbal_ismail95/the-wall` is Public in Quay before submission. The manifests contain no pull secret. Successful pulls by this OKD cluster alone do not prove that Jonas can pull anonymously.

## 4. Prerequisites

- Access to the assigned OKD 4.22 project.
- `oc` installed and logged in.
- Podman installed for local builds.
- Quay credentials with permission to push to `ikbal_ismail95/the-wall`.
- Public web images, or a separately documented pull secret.
- Enough project quota for two web Pods, one database Pod, the PVC and temporary test workloads.

Check the connection and project:

```bash
oc whoami
oc project student-ikbal-ismail-lerniastudent-se
```

Log in to Quay when building:

```bash
podman login quay.io
```

Use a Quay-generated CLI password/token. Never commit it or include it in evidence.

## 5. Build commands

### Build and push v2

The submitted `app/app.py` is the v2 source.

```bash
cd ~/the-wall-submission/inlamning/app
podman build --arch amd64 \
  -t quay.io/ikbal_ismail95/the-wall:v2 .
podman push quay.io/ikbal_ismail95/the-wall:v2
```

### Build and push v1

This uses a temporary copy and does not modify the submitted v2 source.

```bash
cd ~/the-wall-submission/inlamning/app
TMP_BUILD=$(mktemp -d)

cp app.py Containerfile requirements.txt start.sh "$TMP_BUILD"/

sed -i \
  -e 's/The Wall v2 | OKD Lab/The Wall | OKD Lab/' \
  -e 's/THE WALL_ v2/THE WALL_/' \
  "$TMP_BUILD/app.py"

podman build --arch amd64 \
  -t quay.io/ikbal_ismail95/the-wall:v1 "$TMP_BUILD"

podman push quay.io/ikbal_ismail95/the-wall:v1
rm -rf "$TMP_BUILD"
```

## 6. Installation instructions

Do **not** run `oc apply -f manifests/` blindly. The directory contains a Secret template with placeholders, and the components have a required startup order.

### 6.1 Create the real Secret locally

For a fresh installation, run:

```bash
umask 077
openssl rand -hex 24 > ~/.wall-db-password

oc create secret generic wall-db-secret \
  --from-literal=DB_USER=walluser \
  --from-literal=DB_PASSWORD="$(cat ~/.wall-db-password)"

oc label secret wall-db-secret \
  app.kubernetes.io/part-of=the-wall --overwrite
```

Keep `~/.wall-db-password` outside the Git repository. Do not print it or commit it.

If `wall-db-secret` already exists and contains the correct credentials, do not create it again.

### 6.2 Case A: fresh installation with a new empty PVC

Use a clean assigned project. Do not delete an existing PVC unless you intentionally want to erase its data.

```bash
cd ~/the-wall-submission
oc project student-ikbal-ismail-lerniastudent-se

oc apply -f inlamning/manifests/01-configmap.yaml
```

Create the Secret as described above, then continue:

```bash
oc apply -f inlamning/manifests/03-pvc.yaml
oc apply -f inlamning/manifests/04-db-deployment.yaml
oc apply -f inlamning/manifests/05-db-service.yaml

oc rollout status deployment/wall-db --timeout=300s

oc apply -f inlamning/manifests/06-web-deployment.yaml
oc apply -f inlamning/manifests/07-web-service.yaml
oc apply -f inlamning/manifests/08-route.yaml
oc apply -f inlamning/manifests/09-networkpolicy.yaml
oc apply -f inlamning/manifests/10-hpa.yaml

oc rollout status deployment/wall-web --timeout=420s
```

The `gp3-csi` PVC initially reported `WaitForFirstConsumer`. That was normal: it became Bound after the database Pod consumed it.

On an empty volume, PostgreSQL runs `initdb`, creates the configured database and user, and the web startup creates the `messages` table if it does not exist.

### 6.3 Case B: recreation while preserving existing data

Preserve both:

- `wall-db-secret`
- `wall-db-data`

Record their UIDs before starting:

```bash
oc get pvc wall-db-data -o jsonpath='{.metadata.uid}{"\n"}'
oc get secret wall-db-secret -o jsonpath='{.metadata.uid}{"\n"}'
```

Stop writes and shut down in order:

```bash
oc delete hpa wall-web
oc scale deployment/wall-web --replicas=0
```

Wait until no web Pods remain, then:

```bash
oc scale deployment/wall-db --replicas=0
```

Wait until no database Pod remains. Delete only the application objects being recreated:

```bash
oc delete deployment wall-web
oc delete deployment wall-db
oc delete service wall-web
oc delete service wall-db
oc delete route wall-web
oc delete networkpolicy wall-allow-db-from-web
```

Do **not** delete the Secret or PVC. Recreate the database first:

```bash
oc apply -f inlamning/manifests/01-configmap.yaml
oc apply -f inlamning/manifests/04-db-deployment.yaml
oc apply -f inlamning/manifests/05-db-service.yaml
oc rollout status deployment/wall-db --timeout=300s
```

Then recreate the web tier:

```bash
oc apply -f inlamning/manifests/06-web-deployment.yaml
oc apply -f inlamning/manifests/07-web-service.yaml
oc apply -f inlamning/manifests/08-route.yaml
oc apply -f inlamning/manifests/09-networkpolicy.yaml
oc apply -f inlamning/manifests/10-hpa.yaml
oc rollout status deployment/wall-web --timeout=420s
```

Compare the Secret/PVC UIDs and verify the old messages before writing a new one.

## 7. Verification commands

```bash
oc get pods -o wide
oc get pvc wall-db-data
oc get hpa wall-web
oc get route wall-web
```

Test HTTPS and HTTP redirection:

```bash
ROUTE=$(oc get route wall-web -o jsonpath='{.spec.host}')

curl -fsS "https://$ROUTE/health"

curl -sS -o /dev/null \
  -w 'http=%{http_code} redirect=%{redirect_url}\n' \
  "http://$ROUTE/"
```

Write and read a unique fictitious message:

```bash
MSG="manual-$(date -u +%Y%m%dT%H%M%SZ)"

curl -fsS -L \
  -o /tmp/wall-readback.html \
  -w 'final_http=%{http_code}\n' \
  --data-urlencode "author=Fiktiv Testperson" \
  --data-urlencode "message=$MSG" \
  "https://$ROUTE/post"

grep -F "$MSG" /tmp/wall-readback.html
```

Inspect the stored rows:

```bash
oc exec deployment/wall-db -- \
  psql -U walluser -d walldb \
  -c 'SELECT id,author,message,created_at FROM messages ORDER BY id;'
```

## 8. Evidence locations and known limitations

Evidence is in `inlamning/tester/bevis/`:

- `v1-v4-baseline.txt`: build IDs, running image digests, dependencies, UIDs, security contexts and environment references.
- `v1-empty-db-init.txt`: isolated startup test on 2026-12-22 using the v1 image and a temporary new empty PVC. The evidence contains PostgreSQL `initdb` and readiness logs, web `Database initialized`, an empty `messages` table (`rows_before_write=0`), v1 HTTP read/write verification (`final_http=200`), and SQL verification (`matching_rows_after_write=1`). The temporary Pods, Service and PVC were deleted afterward; the original `wall-db-data` remained Bound.
- `v2-traffic.txt`: verified HTTPS, HTTP redirect, POST and readback.
- `v3-network.txt`: web-to-database, client-to-web and blocked client-to-database tests.
- `v5-password-rotation.txt`: password rotation and corrected Service-DNS authentication tests.
- `v6-persistence.txt`: messages, Pod/PVC UIDs and shared data.
- `v7-baseline.txt`, `v7-loadtest.txt`: CPU, HPA and replica observations.
- `v8-release-rollback.txt`, `v1-v2-source.diff`: releases, invalid image and rollback.
- `v9-incident1-service-selector.txt`, `v9-incident2-db-name.txt`: both drift incidents.
- `v10-recreation.txt`, `final-state.txt`: recreation with preserved data and final state.


Known limitations and remaining status notes:

1. Quay Public visibility still needs explicit confirmation, and Jonas should be able to pull both web images.
2. The web interface currently allows anyone who can reach the Route to read and write messages; it has no login system.
3. A PVC preserves data across Pod replacement but is not a backup. `pg_dump` backup/restore is proposed, not tested.
4. Some earlier draft test harnesses contained errors. The raw evidence records these errors and transient 502 responses; they are not hidden or presented as clean single-script passes.
5. Jonas’s unexpected-incident exercise is still pending and must be documented after it occurs.
