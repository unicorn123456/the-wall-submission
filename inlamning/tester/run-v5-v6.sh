#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/../.." || exit 1
mkdir -p inlamning/tester/bevis

V5=inlamning/tester/bevis/v5-password-rotation.txt
V6=inlamning/tester/bevis/v6-persistence.txt
OLD="$HOME/.wall-db-password"
NEW="$HOME/.wall-db-password-new"

[ -f "$OLD" ] || { echo "Missing $OLD"; exit 1; }
rm -f "$NEW"

RUN_ID=$(date -u +%Y%m%dT%H%M%SZ)
ROUTE=$(oc get route wall-web -o jsonpath='{.spec.host}')

echo "RUN_ID=$RUN_ID"
echo "Route=https://$ROUTE"

db_sql() {
  oc exec deployment/wall-db -- \
    psql -U walluser -d walldb -At -F '|' -c "$1"
}

password_test() {
  cat "$1" | oc exec -i deployment/wall-db -- sh -c '
    IFS= read -r PW
    export PGPASSWORD="$PW"
    unset PW
    exec psql -w -h 127.0.0.1 -U "$POSTGRES_USER" \
      -d "$POSTGRES_DB" -Atc "SELECT current_user"
  '
}

oc rollout status deployment/wall-db --timeout=240s
oc rollout status deployment/wall-web --timeout=420s

# V6: write three unique fictitious messages.
{
  echo "UTC start: $(date -u)"
  echo "Run ID: $RUN_ID"
  echo "Test: three unique messages through the HTTPS Route"
} > "$V6"

for N in 1 2 3; do
  MSG="persist-$RUN_ID-$N"
  CODE=$(curl -sS -L -o "/tmp/wall-persist-$N.html" \
    -w '%{http_code}' \
    --data-urlencode "author=Fiktiv Persistens" \
    --data-urlencode "message=$MSG" \
    "https://$ROUTE/post")

  grep -F "$MSG" "/tmp/wall-persist-$N.html" >/dev/null
  [ "$CODE" = "200" ]
  echo "message=$MSG final_http=$CODE readback=yes" >> "$V6"
done

COUNT=$(db_sql \
  "SELECT count(*) FROM messages WHERE message LIKE 'persist-$RUN_ID-%';" |
  tr -d '[:space:]')
[ "$COUNT" = "3" ]

{
  echo "SQL count for run markers: $COUNT"
  db_sql "SELECT id,author,message FROM messages WHERE message LIKE 'persist-$RUN_ID-%' ORDER BY id;"
} >> "$V6"

db_sql \
  "SELECT id,author,message,created_at FROM messages ORDER BY id;" \
  > /tmp/wall-before-rotation.txt

DB_POD_BEFORE=$(oc get pods -l app=wall-db \
  -o jsonpath='{.items[0].metadata.name}')
DB_UID_BEFORE=$(oc get pod "$DB_POD_BEFORE" \
  -o jsonpath='{.metadata.uid}')
PVC_UID_BEFORE=$(oc get pvc wall-db-data \
  -o jsonpath='{.metadata.uid}')

{
  echo "DB pod before: $DB_POD_BEFORE"
  echo "DB pod UID before: $DB_UID_BEFORE"
  echo "PVC UID before: $PVC_UID_BEFORE"
} >> "$V6"

# V5: controlled password rotation.
{
  echo "UTC start: $(date -u)"
  echo "Planned interruption: web availability while the DB role, Secret and web processes are changed."
  echo "Rollback plan: restore the old role password and old Secret, then restart web; never delete the PVC."
  echo "Password values are not printed."
} > "$V5"

openssl rand -hex 24 > "$NEW"
chmod 600 "$NEW"

NEW_PW=$(tr -d '\r\n' < "$NEW")
printf "ALTER ROLE walluser PASSWORD '%s';\n" "$NEW_PW" |
  oc exec -i deployment/wall-db -- \
    psql -U walluser -d walldb -v ON_ERROR_STOP=1 \
    >> "$V5" 2>&1
unset NEW_PW

# Create the replacement Secret without putting the password in command arguments.
TMP_SECRET=$(mktemp -d)
chmod 700 "$TMP_SECRET"
printf '%s' walluser > "$TMP_SECRET/DB_USER"
tr -d '\r\n' < "$NEW" > "$TMP_SECRET/DB_PASSWORD"

oc create secret generic wall-db-secret \
  --from-file="$TMP_SECRET/DB_USER" \
  --from-file="$TMP_SECRET/DB_PASSWORD" \
  --dry-run=client -o yaml |
  oc apply -f - >> "$V5" 2>&1

rm -rf "$TMP_SECRET"

oc label secret wall-db-secret \
  app.kubernetes.io/part-of=the-wall --overwrite >> "$V5" 2>&1

# Avoid retaining another copy in the apply annotation.
oc annotate secret wall-db-secret \
  kubectl.kubernetes.io/last-applied-configuration- \
  >> "$V5" 2>&1 || true

{
  echo "DB restart not required for ALTER ROLE on the running server."
  echo "Web restart required because DB_CONFIG is read from environment at process start."
} >> "$V5"

oc rollout restart deployment/wall-web >> "$V5" 2>&1
oc rollout status deployment/wall-web --timeout=420s >> "$V5" 2>&1
echo "Web available again: $(date -u)" >> "$V5"

# Old password must fail on a new TCP connection.
set +e
password_test "$OLD" > /tmp/wall-old-password-test.txt 2>&1
OLD_RC=$?
set -e

{
  echo "Old password test through oc exec and new TCP connection to 127.0.0.1:5432"
  echo "exit=$OLD_RC; nonzero expected"
  cat /tmp/wall-old-password-test.txt
} >> "$V5"

[ "$OLD_RC" -ne 0 ] || {
  echo "ERROR: old password still accepted"
  exit 1
}

# New password must succeed.
if password_test "$NEW" > /tmp/wall-new-password-test.txt 2>&1; then
  {
    echo "New password test through oc exec and new TCP connection to 127.0.0.1:5432"
    echo "exit=0; success expected"
    cat /tmp/wall-new-password-test.txt
  } >> "$V5"
else
  echo "ERROR: new password rejected; rotation incomplete. Do not rerun." |
    tee -a "$V5"
  exit 1
fi

# Existing rows must be unchanged.
db_sql \
  "SELECT id,author,message,created_at FROM messages ORDER BY id;" \
  > /tmp/wall-after-rotation.txt

{
  echo "Data comparison before/after rotation; empty diff expected:"
  diff -u /tmp/wall-before-rotation.txt /tmp/wall-after-rotation.txt
  sha256sum /tmp/wall-before-rotation.txt /tmp/wall-after-rotation.txt
} >> "$V5"

curl -sS "https://$ROUTE/" -o /tmp/wall-v5-read.html
for N in 1 2 3; do
  grep -F "persist-$RUN_ID-$N" /tmp/wall-v5-read.html >/dev/null
done

MSG="after-rotation-$RUN_ID"
CODE=$(curl -sS -L -o /tmp/wall-v5-write.html \
  -w '%{http_code}' \
  --data-urlencode "author=Fiktiv Rotation" \
  --data-urlencode "message=$MSG" \
  "https://$ROUTE/post")

grep -F "$MSG" /tmp/wall-v5-write.html >/dev/null
[ "$CODE" = "200" ]

echo "Application after rotation: previous messages readable; new message=$MSG final_http=$CODE readback=yes" >> "$V5"

# Only after successful verification, make this the current local password file.
cp "$NEW" "$OLD"
chmod 600 "$OLD"
rm -f "$NEW"
echo "Local current-password file updated; value not printed." >> "$V5"

# V6: replace only the database Pod.
oc delete pod "$DB_POD_BEFORE" --wait=true >> "$V6" 2>&1

DB_POD_AFTER=""
for i in $(seq 1 60); do
  CANDIDATE=$(oc get pods -l app=wall-db \
    -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)

  if [ -n "$CANDIDATE" ] && [ "$CANDIDATE" != "$DB_POD_BEFORE" ]; then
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
  echo "ERROR: replacement DB Pod did not become ready"
  exit 1
}

DB_UID_AFTER=$(oc get pod "$DB_POD_AFTER" \
  -o jsonpath='{.metadata.uid}')
PVC_UID_AFTER=$(oc get pvc wall-db-data \
  -o jsonpath='{.metadata.uid}')

{
  echo "DB pod after: $DB_POD_AFTER"
  echo "DB pod UID after: $DB_UID_AFTER"
  echo "PVC UID after: $PVC_UID_AFTER"
} >> "$V6"

[ "$DB_UID_BEFORE" != "$DB_UID_AFTER" ]
[ "$PVC_UID_BEFORE" = "$PVC_UID_AFTER" ]

COUNT=$(db_sql \
  "SELECT count(*) FROM messages WHERE message LIKE 'persist-$RUN_ID-%';" |
  tr -d '[:space:]')
[ "$COUNT" = "3" ]
echo "SQL count after DB Pod replacement: $COUNT" >> "$V6"

curl -sS "https://$ROUTE/" -o /tmp/wall-v6-route.html
for N in 1 2 3; do
  grep -F "persist-$RUN_ID-$N" /tmp/wall-v6-route.html >/dev/null
done
echo "Route readback after DB Pod replacement: all three messages found" >> "$V6"

# Start new web processes and verify every web Pod returns the same stored data.
WEB_BEFORE=$(oc get pods -l app=wall-web \
  -o jsonpath='{.items[*].metadata.name}')

oc rollout restart deployment/wall-web >> "$V6" 2>&1
oc rollout status deployment/wall-web --timeout=420s >> "$V6" 2>&1

WEB_AFTER=$(oc get pods -l app=wall-web \
  -o jsonpath='{.items[*].metadata.name}')

{
  echo "Web pods before restart: $WEB_BEFORE"
  echo "Web pods after restart: $WEB_AFTER"
} >> "$V6"

for POD in $WEB_AFTER; do
  oc exec "$POD" -- python -c '
import sys,socket,urllib.request
h=urllib.request.urlopen("http://127.0.0.1:8080/",timeout=5).read().decode()
markers=["persist-"+sys.argv[1]+"-"+str(i) for i in (1,2,3)]
print(socket.gethostname(),[(m,m in h) for m in markers])
assert all(m in h for m in markers)
' "$RUN_ID" >> "$V6" 2>&1
done

{
  echo "UTC end: $(date -u)"
  oc get pods -l app.kubernetes.io/part-of=the-wall -o wide
  oc get pvc wall-db-data
  oc get hpa wall-web
  echo "Script finished; inspect evidence before marking tests passed."
} >> "$V6" 2>&1

echo "Finished. Evidence saved in $V5 and $V6"
