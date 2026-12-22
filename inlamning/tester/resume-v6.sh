#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/../.." || exit 1

V5=inlamning/tester/bevis/v5-password-rotation.txt
V6=inlamning/tester/bevis/v6-persistence.txt
RUN_ID=20261222T191933Z
ROUTE=$(oc get route wall-web -o jsonpath='{.spec.host}')
PWFILE="$HOME/.wall-db-password"

[ -f "$PWFILE" ] || { echo "Missing current password file"; exit 1; }
[ -f "$V6" ] || { echo "Missing original V6 evidence"; exit 1; }

# Prevent accidental repetition of the Pod-replacement test.
if grep -q '^DB pod UID after:' "$V6"; then
  echo "V6 already contains an after-UID. Stop and inspect instead of rerunning."
  exit 1
fi

db_sql() {
  oc exec deployment/wall-db -- \
    psql -U walluser -d walldb -At -F '|' -c "$1"
}

# Safety check: local password file must match the current Secret.
SECRET_PW=$(oc get secret wall-db-secret \
  -o jsonpath='{.data.DB_PASSWORD}' | base64 -d)
LOCAL_PW=$(tr -d '\r\n' < "$PWFILE")
[ "$SECRET_PW" = "$LOCAL_PW" ] || {
  echo "STOP: current password file does not match the Secret."
  exit 1
}
unset SECRET_PW LOCAL_PW

oc rollout status deployment/wall-db --timeout=240s
oc rollout status deployment/wall-web --timeout=420s

# Finish V5: application reads old messages and writes a new one.
curl -sS --max-time 15 "https://$ROUTE/" \
  -o /tmp/wall-v5-read-final.html

for N in 1 2 3; do
  grep -F "persist-$RUN_ID-$N" /tmp/wall-v5-read-final.html >/dev/null
done

MSG="after-rotation-$RUN_ID"
EXISTING=$(db_sql \
  "SELECT count(*) FROM messages WHERE message='$MSG';" |
  tr -d '[:space:]')

[ "$EXISTING" = "0" ] || {
  echo "STOP: post-rotation message already exists. Do not rerun."
  exit 1
}

CODE=$(curl -sS -L --max-time 20 \
  -o /tmp/wall-v5-write-final.html \
  -w '%{http_code}' \
  --data-urlencode "author=Fiktiv Rotation" \
  --data-urlencode "message=$MSG" \
  "https://$ROUTE/post")

[ "$CODE" = "200" ]
grep -F "$MSG" /tmp/wall-v5-write-final.html >/dev/null

NEW_COUNT=$(db_sql \
  "SELECT count(*) FROM messages WHERE message='$MSG';" |
  tr -d '[:space:]')
[ "$NEW_COUNT" = "1" ]

{
  echo "UTC post-rotation application verification: $(date -u)"
  echo "Previous three messages readable through Route: yes"
  echo "New message=$MSG final_http=$CODE readback=yes SQL_count=$NEW_COUNT"
  db_sql "SELECT id,author,message FROM messages WHERE message LIKE 'persist-$RUN_ID-%' OR message='$MSG' ORDER BY id;"
} >> "$V5"

# Resume V6 with the original three messages and original UIDs.
COUNT=$(db_sql \
  "SELECT count(*) FROM messages WHERE message LIKE 'persist-$RUN_ID-%';" |
  tr -d '[:space:]')
[ "$COUNT" = "3" ]

DB_POD_BEFORE=$(oc get pods -l app=wall-db \
  -o jsonpath='{.items[0].metadata.name}')
DB_UID_BEFORE=$(oc get pod "$DB_POD_BEFORE" \
  -o jsonpath='{.metadata.uid}')
PVC_UID_BEFORE=$(oc get pvc wall-db-data \
  -o jsonpath='{.metadata.uid}')

ORIGINAL_DB_UID=$(sed -n 's/^DB pod UID before: //p' "$V6" | head -n1)
ORIGINAL_PVC_UID=$(sed -n 's/^PVC UID before: //p' "$V6" | head -n1)

[ "$DB_UID_BEFORE" = "$ORIGINAL_DB_UID" ] || {
  echo "STOP: DB Pod changed since the original V6 evidence."
  exit 1
}
[ "$PVC_UID_BEFORE" = "$ORIGINAL_PVC_UID" ] || {
  echo "STOP: PVC changed since the original V6 evidence."
  exit 1
}

{
  echo "UTC V6 resumed: $(date -u)"
  echo "Resuming after corrected Service-DNS password tests; no rotation repeated."
  echo "DB pod before deletion: $DB_POD_BEFORE"
  echo "DB pod UID before deletion: $DB_UID_BEFORE"
  echo "PVC UID before deletion: $PVC_UID_BEFORE"
} >> "$V6"

oc delete pod "$DB_POD_BEFORE" --wait=true >> "$V6" 2>&1

DB_POD_AFTER=""
for i in $(seq 1 60); do
  CANDIDATE=$(oc get pods -l app=wall-db \
    -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' |
    grep -vx "$DB_POD_BEFORE" | head -n1 || true)

  if [ -n "$CANDIDATE" ]; then
    READY=$(oc get pod "$CANDIDATE" \
      -o jsonpath='{.status.containerStatuses[0].ready}' \
      2>/dev/null || true)

    if [ "$READY" = "true" ]; then
      DB_POD_AFTER="$CANDIDATE"
      break
    fi
  fi
  sleep 5
done

[ -n "$DB_POD_AFTER" ] || {
  echo "ERROR: replacement DB Pod did not become Ready" | tee -a "$V6"
  exit 1
}

DB_UID_AFTER=$(oc get pod "$DB_POD_AFTER" \
  -o jsonpath='{.metadata.uid}')
PVC_UID_AFTER=$(oc get pvc wall-db-data \
  -o jsonpath='{.metadata.uid}')

[ "$DB_UID_BEFORE" != "$DB_UID_AFTER" ]
[ "$PVC_UID_BEFORE" = "$PVC_UID_AFTER" ]

{
  echo "DB pod after deletion: $DB_POD_AFTER"
  echo "DB pod UID after deletion: $DB_UID_AFTER"
  echo "PVC UID after deletion: $PVC_UID_AFTER"
  echo "Pod UID changed: yes; PVC UID unchanged: yes"
} >> "$V6"

COUNT=$(db_sql \
  "SELECT count(*) FROM messages WHERE message LIKE 'persist-$RUN_ID-%';" |
  tr -d '[:space:]')
[ "$COUNT" = "3" ]
echo "SQL message count after DB Pod replacement: $COUNT" >> "$V6"

# Wait for web readiness and Route recovery after the DB interruption.
ROUTE_OK=0
for i in $(seq 1 40); do
  if curl -sS --max-time 5 "https://$ROUTE/" \
      -o /tmp/wall-v6-route-final.html 2>/tmp/wall-v6-curl-error.txt &&
     grep -F "persist-$RUN_ID-1" /tmp/wall-v6-route-final.html >/dev/null &&
     grep -F "persist-$RUN_ID-2" /tmp/wall-v6-route-final.html >/dev/null &&
     grep -F "persist-$RUN_ID-3" /tmp/wall-v6-route-final.html >/dev/null; then
    ROUTE_OK=1
    break
  fi
  sleep 3
done

[ "$ROUTE_OK" = "1" ] || {
  cat /tmp/wall-v6-curl-error.txt
  echo "ERROR: Route did not recover with all messages" | tee -a "$V6"
  exit 1
}

echo "Route readback after DB Pod replacement: all three messages found" >> "$V6"

# Replace web Pods and verify every new web Pod reads the same data.
WEB_BEFORE=$(oc get pods -l app=wall-web \
  -o jsonpath='{.items[*].metadata.name}')

oc rollout restart deployment/wall-web >> "$V6" 2>&1
oc rollout status deployment/wall-web --timeout=420s >> "$V6" 2>&1

WEB_AFTER=$(oc get pods -l app=wall-web \
  -o jsonpath='{.items[*].metadata.name}')

{
  echo "Web Pods before restart: $WEB_BEFORE"
  echo "Web Pods after restart: $WEB_AFTER"
} >> "$V6"

for POD in $WEB_AFTER; do
  oc exec "$POD" -- python -c '
import sys, socket, urllib.request
run_id = sys.argv[1]
html = urllib.request.urlopen(
    "http://127.0.0.1:8080/", timeout=5
).read().decode()
markers = ["persist-"+run_id+"-"+str(i) for i in (1,2,3)]
print(socket.gethostname(), [(m, m in html) for m in markers])
assert all(m in html for m in markers)
' "$RUN_ID" >> "$V6" 2>&1
done

{
  echo "UTC V6 finished: $(date -u)"
  oc get pods -l app.kubernetes.io/part-of=the-wall -o wide
  oc get pvc wall-db-data
  oc get hpa wall-web
} >> "$V6" 2>&1

echo "Finished. Inspect $V5 and $V6 before marking them passed."
