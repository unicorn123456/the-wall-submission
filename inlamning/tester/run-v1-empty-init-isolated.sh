#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/../.." || exit 1

EV=inlamning/tester/bevis/v1-empty-db-init.txt
RUN_ID=$(date -u +%Y%m%dT%H%M%SZ)
PF=""
CREATED=0

cleanup() {
  rc=$?
  trap - EXIT
  set +e

  if [ -n "$PF" ]; then
    kill "$PF" >/dev/null 2>&1
  fi

  if [ "$CREATED" = "1" ]; then
    if [ "$rc" -ne 0 ]; then
      {
        echo "=== Failure diagnostics ==="
        oc describe pod wall-v1-init-db
        oc describe pod wall-v1-init-web
        oc logs wall-v1-init-db --tail=200
        oc logs wall-v1-init-web --tail=200
      } >>"$EV" 2>&1
    fi

    oc delete pod wall-v1-init-web --ignore-not-found --wait=true >>"$EV" 2>&1
    oc delete pod wall-v1-init-db --ignore-not-found --wait=true >>"$EV" 2>&1
    oc delete service wall-v1-init-db --ignore-not-found >>"$EV" 2>&1
    oc delete pvc wall-v1-init-data --ignore-not-found --wait=true >>"$EV" 2>&1
  fi

  {
    echo "=== Final state after temporary cleanup: $(date -u) ==="
    oc get pods -o wide
    oc get pvc
  } >>"$EV" 2>&1

  tail -n 60 "$EV"
  exit "$rc"
}
trap cleanup EXIT

# Refuse to overwrite anything from an earlier attempt.
for r in \
  pod/wall-v1-init-db \
  pod/wall-v1-init-web \
  service/wall-v1-init-db \
  pvc/wall-v1-init-data
do
  if oc get "$r" >/dev/null 2>&1; then
    echo "STOP: temporary resource already exists: $r"
    exit 1
  fi
done

oc get secret wall-db-secret >/dev/null
[ "$(oc get configmap wall-config -o jsonpath='{.data.DB_NAME}')" = "walldb" ]
oc rollout status deployment/wall-db --timeout=180s
oc rollout status deployment/wall-web --timeout=180s

# Temporary database, Service and empty PVC.
cat >/tmp/wall-v1-init-db.yaml <<'YAML'
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: wall-v1-init-data
  labels:
    app.kubernetes.io/part-of: the-wall
spec:
  accessModes:
    - ReadWriteOnce
  resources:
    requests:
      storage: 1Gi
---
apiVersion: v1
kind: Service
metadata:
  name: wall-v1-init-db
  labels:
    app.kubernetes.io/part-of: the-wall
spec:
  type: ClusterIP
  selector:
    app: wall-v1-init-db
  ports:
    - port: 5432
      targetPort: 5432
      protocol: TCP
---
apiVersion: v1
kind: Pod
metadata:
  name: wall-v1-init-db
  labels:
    app: wall-v1-init-db
    app.kubernetes.io/part-of: the-wall
spec:
  restartPolicy: Never
  activeDeadlineSeconds: 900
  securityContext:
    runAsNonRoot: true
    seccompProfile:
      type: RuntimeDefault
  containers:
    - name: db
      image: quay.io/kurs/postgresql:2026-10-29
      env:
        - name: POSTGRES_USER
          valueFrom:
            secretKeyRef:
              name: wall-db-secret
              key: DB_USER
        - name: POSTGRES_PASSWORD
          valueFrom:
            secretKeyRef:
              name: wall-db-secret
              key: DB_PASSWORD
        - name: POSTGRES_DB
          valueFrom:
            configMapKeyRef:
              name: wall-config
              key: DB_NAME
        - name: PGDATA
          value: /var/lib/postgresql/data/pgdata
      ports:
        - containerPort: 5432
      volumeMounts:
        - name: data
          mountPath: /var/lib/postgresql/data
      securityContext:
        allowPrivilegeEscalation: false
        capabilities:
          drop:
            - ALL
      resources:
        requests:
          cpu: 100m
          memory: 256Mi
        limits:
          cpu: 500m
          memory: 512Mi
  volumes:
    - name: data
      persistentVolumeClaim:
        claimName: wall-v1-init-data
YAML

# Temporary web Pod using the v1 image.
cat >/tmp/wall-v1-init-web.yaml <<'YAML'
apiVersion: v1
kind: Pod
metadata:
  name: wall-v1-init-web
  labels:
    app: wall-v1-init-web
    app.kubernetes.io/part-of: the-wall
spec:
  restartPolicy: Never
  activeDeadlineSeconds: 900
  securityContext:
    runAsNonRoot: true
    seccompProfile:
      type: RuntimeDefault
  containers:
    - name: web
      image: quay.io/ikbal_ismail95/the-wall:v1
      env:
        - name: DB_HOST
          value: wall-v1-init-db
        - name: DB_PORT
          value: "5432"
        - name: DB_NAME
          valueFrom:
            configMapKeyRef:
              name: wall-config
              key: DB_NAME
        - name: DB_USER
          valueFrom:
            secretKeyRef:
              name: wall-db-secret
              key: DB_USER
        - name: DB_PASSWORD
          valueFrom:
            secretKeyRef:
              name: wall-db-secret
              key: DB_PASSWORD
      ports:
        - containerPort: 8080
      securityContext:
        allowPrivilegeEscalation: false
        capabilities:
          drop:
            - ALL
      resources:
        requests:
          cpu: 100m
          memory: 128Mi
        limits:
          cpu: 200m
          memory: 256Mi
YAML

{
  echo "V1 isolated empty-database initialization test"
  echo "UTC start: $(date -u)"
  echo "Run ID: $RUN_ID"
  echo "Purpose: archive V1 startup evidence using a new empty PVC without altering the running application or wall-db-data."
  echo "Temporary resources: wall-v1-init-data, wall-v1-init-db and wall-v1-init-web."
  echo "The existing Secret is referenced read-only; no Secret values are printed."
  echo "Expected: initdb in DB logs, Database initialized in web logs, an empty messages table, and working v1 HTTP read/write."
} >"$EV"

CREATED=1
oc apply -f /tmp/wall-v1-init-db.yaml >>"$EV" 2>&1

# Wait for actual initialization, not merely a Running container.
DB_READY=0
for i in $(seq 1 72); do
  oc logs wall-v1-init-db >/tmp/wall-v1-db.log 2>/dev/null || true

  if grep -q 'PostgreSQL init process complete' /tmp/wall-v1-db.log &&
     grep -q 'database system is ready to accept connections' /tmp/wall-v1-db.log
  then
    DB_READY=1
    break
  fi
  sleep 5
done

if [ "$DB_READY" != "1" ]; then
  echo "Database initialization did not complete within 360 seconds" >>"$EV"
  exit 1
fi

oc apply -f /tmp/wall-v1-init-web.yaml >>"$EV" 2>&1

WEB_READY=0
for i in $(seq 1 72); do
  oc logs wall-v1-init-web >/tmp/wall-v1-web.log 2>/dev/null || true

  if grep -q 'Database initialized' /tmp/wall-v1-web.log; then
    WEB_READY=1
    break
  fi

  PHASE=$(oc get pod wall-v1-init-web \
    -o jsonpath='{.status.phase}' 2>/dev/null || true)

  if [ "$PHASE" = "Failed" ]; then
    break
  fi
  sleep 5
done

if [ "$WEB_READY" != "1" ]; then
  echo "Web initialization did not complete within 360 seconds" >>"$EV"
  exit 1
fi

{
  echo "=== Temporary PVC and Pods ==="
  oc get pvc wall-v1-init-data
  oc get pod wall-v1-init-db -o wide
  oc get pod wall-v1-init-web -o wide

  echo "=== Database initialization log ==="
  cat /tmp/wall-v1-db.log

  echo "=== Web initialization log ==="
  cat /tmp/wall-v1-web.log

  echo "=== Temporary running image IDs ==="
  oc get pod wall-v1-init-web \
    -o jsonpath='{.status.containerStatuses[0].imageID}{"\n"}'
  oc get pod wall-v1-init-db \
    -o jsonpath='{.status.containerStatuses[0].imageID}{"\n"}'
} >>"$EV" 2>&1

# Prove that the application created an empty messages table.
oc exec -i wall-v1-init-web -- python - >>"$EV" 2>&1 <<'PY'
from app import connect

with connect() as c:
    table = c.execute(
        "SELECT to_regclass('public.messages')"
    ).fetchone()[0]
    rows = c.execute(
        "SELECT count(*) FROM messages"
    ).fetchone()[0]

    print("table=", table)
    print("rows_before_write=", rows)

    assert str(table) == "messages"
    assert rows == 0
PY

# Test the actual v1 HTTP process through direct Pod port-forward.
oc port-forward pod/wall-v1-init-web 18089:8080 \
  >/tmp/wall-v1-pf.log 2>&1 &
PF=$!

HTTP_READY=0
for i in $(seq 1 20); do
  if curl -fsS --max-time 5 \
      http://127.0.0.1:18089/health \
      >/tmp/wall-v1-health.json 2>/dev/null
  then
    HTTP_READY=1
    break
  fi
  sleep 1
done

[ "$HTTP_READY" = "1" ]

curl -fsS --max-time 10 \
  http://127.0.0.1:18089/ \
  -o /tmp/wall-v1-index.html

grep -q '<h1>THE WALL_</h1>' /tmp/wall-v1-index.html

MSG="v1-empty-init-$RUN_ID"

CODE=$(curl -sS -L --max-time 20 \
  -o /tmp/wall-v1-post.html \
  -w '%{http_code}' \
  --data-urlencode "author=Fiktiv V1" \
  --data-urlencode "message=$MSG" \
  http://127.0.0.1:18089/post)

[ "$CODE" = "200" ]
grep -q "$MSG" /tmp/wall-v1-post.html

{
  echo "=== Direct Pod HTTP verification ==="
  echo "Health response:"
  cat /tmp/wall-v1-health.json
  echo
  echo "v1 heading:"
  grep -F '<h1>THE WALL_</h1>' /tmp/wall-v1-index.html
  echo "message=$MSG final_http=$CODE readback=yes"
  grep -F "$MSG" /tmp/wall-v1-post.html
} >>"$EV" 2>&1

kill "$PF" >/dev/null 2>&1 || true
wait "$PF" >/dev/null 2>&1 || true
PF=""

# Confirm that the HTTP write reached the temporary database.
oc exec -i wall-v1-init-web -- python - "$MSG" >>"$EV" 2>&1 <<'PY'
import sys
from app import connect

with connect() as c:
    count = c.execute(
        "SELECT count(*) FROM messages WHERE message = %s",
        (sys.argv[1],),
    ).fetchone()[0]

    print("matching_rows_after_write=", count)
    assert count == 1
PY

{
  echo "V1 RESULT: PASS"
  echo "UTC finish: $(date -u)"
} >>"$EV"

echo "V1 isolated test passed; temporary resources will now be removed."
