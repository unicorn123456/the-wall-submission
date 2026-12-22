#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/../.." || exit 1
mkdir -p inlamning/tester/bevis

EV=inlamning/tester/bevis/v10-recreation.txt
RUN_ID=$(date -u +%Y%m%dT%H%M%SZ)
ROUTE=$(oc get route wall-web -o jsonpath='{.spec.host}')
STARTED=0
DONE=0

recover() {
  rc=$?
  trap - EXIT
  if [ "$STARTED" = "1" ] && [ "$DONE" = "0" ]; then
    echo "=== Automatic recovery after exit $rc: $(date -u) ===" >> "$EV"
    for f in 01-configmap.yaml 04-db-deployment.yaml 05-db-service.yaml; do
      oc apply -f "inlamning/manifests/$f" >> "$EV" 2>&1 || true
    done
    oc rollout status deployment/wall-db --timeout=240s >> "$EV" 2>&1 || true
    for f in 06-web-deployment.yaml 07-web-service.yaml 08-route.yaml 09-networkpolicy.yaml; do
      oc apply -f "inlamning/manifests/$f" >> "$EV" 2>&1 || true
    done
    oc rollout status deployment/wall-web --timeout=420s >> "$EV" 2>&1 || true
    oc apply -f inlamning/manifests/10-hpa.yaml >> "$EV" 2>&1 || true
  fi
  exit "$rc"
}
trap recover EXIT

# Preflight: stop before making changes if anything is unexpected.
[ "$(oc get configmap wall-config -o jsonpath='{.data.DB_NAME}')" = "walldb" ]
[ "$(oc get service wall-db -o jsonpath='{.spec.selector.app}')" = "wall-db" ]
[ "$(oc get deployment wall-web -o jsonpath='{.spec.template.spec.containers[0].image}')" = "quay.io/ikbal_ismail95/the-wall:v2" ]

oc rollout status deployment/wall-db --timeout=180s
oc rollout status deployment/wall-web --timeout=180s
curl -fsS --max-time 15 "https://$ROUTE/" | grep -q 'THE WALL_ v2'

PVC_UID=$(oc get pvc wall-db-data -o jsonpath='{.metadata.uid}')
SECRET_UID=$(oc get secret wall-db-secret -o jsonpath='{.metadata.uid}')
DB_POD=$(oc get pods -l app=wall-db -o jsonpath='{.items[0].metadata.name}')
DB_UID=$(oc get pod "$DB_POD" -o jsonpath='{.metadata.uid}')

# Save every existing row for an exact before/after comparison.
oc exec deployment/wall-db -- psql -U walluser -d walldb -At -F '|' \
  -c 'SELECT id,author,message,created_at FROM messages ORDER BY id;' \
  > /tmp/wall-v10-before.txt

{
  echo "UTC start: $(date -u)"
  echo "Run ID: $RUN_ID"
  echo "Delete/recreate: HPA, wall-web/wall-db Deployments and Services, Route and NetworkPolicy."
  echo "Reapply from delivery: ConfigMap and all deleted/recreated resources."
  echo "Deliberately preserve: wall-db-secret and wall-db-data PVC."
  echo "PVC UID before: $PVC_UID"
  echo "Secret UID before: $SECRET_UID"
  echo "DB Pod before: $DB_POD"
  echo "DB Pod UID before: $DB_UID"
  echo "Existing SQL rows saved: $(wc -l < /tmp/wall-v10-before.txt)"
  echo "Controlled shutdown: remove HPA, stop writers by scaling web to zero and waiting, then scale DB to zero and wait."
  oc get pvc wall-db-data
  oc get secret wall-db-secret
} > "$EV" 2>&1

STARTED=1

# Remove temporary workloads and prevent HPA from restoring web replicas.
oc delete pod wall-loadgen wall-test-client --ignore-not-found >> "$EV" 2>&1 || true
oc delete hpa/wall-web >> "$EV" 2>&1

oc scale deployment/wall-web --replicas=0 >> "$EV" 2>&1
for i in $(seq 1 60); do
  [ -z "$(oc get pods -l app=wall-web -o jsonpath='{.items[*].metadata.name}')" ] && break
  sleep 3
done
[ -z "$(oc get pods -l app=wall-web -o jsonpath='{.items[*].metadata.name}')" ]

oc scale deployment/wall-db --replicas=0 >> "$EV" 2>&1
for i in $(seq 1 60); do
  [ -z "$(oc get pods -l app=wall-db -o jsonpath='{.items[*].metadata.name}')" ] && break
  sleep 3
done
[ -z "$(oc get pods -l app=wall-db -o jsonpath='{.items[*].metadata.name}')" ]

{
  echo "=== Controlled shutdown completed: $(date -u) ==="
  oc get pods -o wide
} >> "$EV" 2>&1

# Delete only the listed application objects, never the Secret or PVC.
oc delete deployment/wall-web >> "$EV" 2>&1
oc delete deployment/wall-db >> "$EV" 2>&1
oc delete service/wall-web >> "$EV" 2>&1
oc delete service/wall-db >> "$EV" 2>&1
oc delete route/wall-web >> "$EV" 2>&1
oc delete networkpolicy/wall-allow-db-from-web >> "$EV" 2>&1

# Recreate database first, using the existing PVC and Secret.
for f in 01-configmap.yaml 04-db-deployment.yaml 05-db-service.yaml; do
  oc apply -f "inlamning/manifests/$f" >> "$EV" 2>&1
done
oc rollout status deployment/wall-db --timeout=300s >> "$EV" 2>&1

# Recreate web and supporting resources; HPA comes last.
for f in 06-web-deployment.yaml 07-web-service.yaml 08-route.yaml 09-networkpolicy.yaml 10-hpa.yaml; do
  oc apply -f "inlamning/manifests/$f" >> "$EV" 2>&1
done
oc rollout status deployment/wall-web --timeout=420s >> "$EV" 2>&1

PVC_UID_AFTER=$(oc get pvc wall-db-data -o jsonpath='{.metadata.uid}')
SECRET_UID_AFTER=$(oc get secret wall-db-secret -o jsonpath='{.metadata.uid}')
DB_POD_AFTER=$(oc get pods -l app=wall-db -o jsonpath='{.items[0].metadata.name}')
DB_UID_AFTER=$(oc get pod "$DB_POD_AFTER" -o jsonpath='{.metadata.uid}')

[ "$PVC_UID_AFTER" = "$PVC_UID" ]
[ "$SECRET_UID_AFTER" = "$SECRET_UID" ]
[ "$DB_UID_AFTER" != "$DB_UID" ]

oc exec deployment/wall-db -- psql -U walluser -d walldb -At -F '|' \
  -c 'SELECT id,author,message,created_at FROM messages ORDER BY id;' \
  > /tmp/wall-v10-after.txt

if diff -u /tmp/wall-v10-before.txt /tmp/wall-v10-after.txt > /tmp/wall-v10-data.diff; then
  DATA_SAME=1
else
  DATA_SAME=0
fi

{
  echo "=== Recreated state: $(date -u) ==="
  echo "DB Pod after: $DB_POD_AFTER"
  echo "DB Pod UID after: $DB_UID_AFTER"
  echo "PVC UID after: $PVC_UID_AFTER"
  echo "Secret UID after: $SECRET_UID_AFTER"
  echo "PVC UID unchanged: yes"
  echo "Secret UID unchanged: yes"
  echo "All pre-recreation SQL rows identical: $DATA_SAME"
  cat /tmp/wall-v10-data.diff
  sha256sum /tmp/wall-v10-before.txt /tmp/wall-v10-after.txt
} >> "$EV" 2>&1

[ "$DATA_SAME" = "1" ]

route_ok() {
  curl -fsS --max-time 10 "https://$ROUTE/" \
    -o /tmp/wall-v10-route.html 2>/dev/null || return 1
  grep -q 'THE WALL_ v2' /tmp/wall-v10-route.html || return 1
  grep -q 'persist-20261222T191933Z-1' /tmp/wall-v10-route.html || return 1
  grep -q 'persist-20261222T191933Z-2' /tmp/wall-v10-route.html || return 1
  grep -q 'persist-20261222T191933Z-3' /tmp/wall-v10-route.html
}

ROUTE_OK=0
for i in $(seq 1 40); do
  if route_ok; then
    ROUTE_OK=1
    break
  fi
  sleep 3
done
[ "$ROUTE_OK" = "1" ]

# Perform one new write and verify it in SQL and through the Route.
MSG="recreated-$RUN_ID"
set +e
CODE=$(curl -sS -L --max-time 30 \
  -o /tmp/wall-v10-post.html -w '%{http_code}' \
  --data-urlencode "author=Fiktiv Återskapande" \
  --data-urlencode "message=$MSG" \
  "https://$ROUTE/post" 2>/tmp/wall-v10-post.err)
POST_RC=$?
set -e

SQL_COUNT=$(oc exec deployment/wall-db -- psql -U walluser -d walldb -Atc \
  "SELECT count(*) FROM messages WHERE message='$MSG';" | tr -d '[:space:]')

READ_OK=0
for i in $(seq 1 30); do
  if curl -fsS --max-time 10 "https://$ROUTE/" \
      -o /tmp/wall-v10-post-read.html 2>/dev/null &&
     grep -Fq "$MSG" /tmp/wall-v10-post-read.html; then
    READ_OK=1
    break
  fi
  sleep 3
done

{
  echo "=== Final V10 write verification ==="
  echo "message=$MSG curl_exit=$POST_RC final_http=$CODE"
  cat /tmp/wall-v10-post.err
  echo "SQL count for new message: $SQL_COUNT"
  echo "Route readback of new message: $READ_OK"
  grep -F "$MSG" /tmp/wall-v10-post-read.html || true
  grep -E '<h1>|persist-20261222T191933Z-' /tmp/wall-v10-route.html || true
} >> "$EV" 2>&1

# If these fail, do not rerun: a write may already have persisted.
[ "$SQL_COUNT" = "1" ]
[ "$READ_OK" = "1" ]
[ "$CODE" = "200" ]

{
  echo "V10 RESULT: PASS"
  oc get pods -o wide
  oc get pvc wall-db-data
  oc get secret wall-db-secret
  oc get hpa wall-web
  oc get route wall-web
  echo "UTC finish: $(date -u)"
} >> "$EV" 2>&1

DONE=1
echo "V10 completed. Evidence: $EV"
tail -n 80 "$EV"
