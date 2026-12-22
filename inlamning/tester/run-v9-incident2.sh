#!/bin/bash
set -uo pipefail

cd "$(dirname "$0")/../.." || exit 1
mkdir -p inlamning/tester/bevis

EV=inlamning/tester/bevis/v9-incident2-db-name.txt
RUN_ID=$(date -u +%Y%m%dT%H%M%SZ)
WRONG=walldb_incident2_missing
ROUTE=$(oc get route wall-web -o jsonpath='{.spec.host}')
FAULT=0

repair_on_exit() {
  rc=$?
  trap - EXIT
  if [ "$FAULT" = "1" ]; then
    echo "=== Automatic recovery after script exit: $(date -u) ===" >> "$EV"
    oc patch configmap wall-config --type=merge \
      -p '{"data":{"DB_NAME":"walldb"}}' >> "$EV" 2>&1
    oc rollout restart deployment/wall-web >> "$EV" 2>&1
    oc rollout status deployment/wall-web --timeout=420s >> "$EV" 2>&1
  fi
  exit "$rc"
}
trap repair_on_exit EXIT

CURRENT_NAME=$(oc get configmap wall-config \
  -o jsonpath='{.data.DB_NAME}')

if [ "$CURRENT_NAME" != "walldb" ]; then
  echo "STOP: unexpected initial DB_NAME=$CURRENT_NAME"
  exit 1
fi

# Do not introduce another fault until Incident 1 has fully recovered.
if ! oc rollout status deployment/wall-web --timeout=180s; then
  echo "STOP: web is not fully ready yet; no fault was introduced."
  exit 1
fi

if ! curl -fsS --max-time 10 "https://$ROUTE/" |
    grep -q 'THE WALL_ v2'; then
  echo "STOP: baseline Route is unhealthy; no fault was introduced."
  exit 1
fi

oc get pods -l app=wall-web --field-selector=status.phase=Running \
  -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' |
  sort > /tmp/wall-i2-before

OLD_POD=$(head -n1 /tmp/wall-i2-before)
if [ -z "$OLD_POD" ]; then
  echo "STOP: no running web Pod found"
  exit 1
fi

{
  echo "=== Incident 2 baseline: $(date -u) ==="
  echo "Run ID: $RUN_ID"
  echo "Planned fault: DB_NAME names a nonexistent database."
  echo "Also verifies whether ConfigMap changes affect an already-running process."
  oc get configmap wall-config -o jsonpath='{.data}{"\n"}'
  oc get service wall-db -o jsonpath='{.spec.selector}{"\n"}'
  oc get endpoints wall-db
  oc get pods -l app=wall-web -o wide
} > "$EV" 2>&1

echo "=== Introduce wrong DB_NAME: $(date -u) ===" >> "$EV"
if ! oc patch configmap wall-config --type=merge \
    -p "{\"data\":{\"DB_NAME\":\"$WRONG\"}}" >> "$EV" 2>&1; then
  echo "Could not introduce fault"
  exit 1
fi
FAULT=1

# A ConfigMap update alone does not change environment variables in a running Pod.
RUNNING_NAME=$(oc exec "$OLD_POD" -- python -c \
  'import os; print(os.environ.get("DB_NAME", ""))' 2>&1)

SQL_BEFORE=$(oc exec "$OLD_POD" -- python -c \
  'from app import connect; c=connect(); print(c.execute("SELECT current_database()").fetchone()[0]); c.close()' 2>&1)

{
  echo "ConfigMap DB_NAME after patch: $WRONG"
  echo "Already-running process DB_NAME: $RUNNING_NAME"
  echo "Same old process, new SQL connection through wall-db Service: $SQL_BEFORE"
  echo "A rollout restart is now required for new processes to receive the changed value."
} >> "$EV" 2>&1

oc rollout restart deployment/wall-web >> "$EV" 2>&1

# Identify Pods created by the faulty rollout.
for i in $(seq 1 30); do
  oc get pods -l app=wall-web \
    -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' |
    sort > /tmp/wall-i2-now
  comm -13 /tmp/wall-i2-before /tmp/wall-i2-now > /tmp/wall-i2-new
  [ -s /tmp/wall-i2-new ] && break
  sleep 2
done

if [ ! -s /tmp/wall-i2-new ]; then
  echo "ERROR: no new Pod appeared; automatic recovery will run."
  exit 1
fi

# Capture initialization errors. Normally initialize() retries before exiting.
DIAGNOSED=0
for i in $(seq 1 30); do
  : > /tmp/wall-i2-logs
  while read -r P; do
    [ -z "$P" ] && continue
    echo "--- logs for $P ---" >> /tmp/wall-i2-logs
    oc logs "$P" --tail=120 >> /tmp/wall-i2-logs 2>&1
    oc logs "$P" --previous --tail=120 >> /tmp/wall-i2-logs 2>&1
  done < /tmp/wall-i2-new

  if grep -q 'database .*does not exist' /tmp/wall-i2-logs; then
    DIAGNOSED=1
  fi
  if grep -q 'RuntimeError: Database could not be initialized' \
      /tmp/wall-i2-logs; then
    break
  fi
  sleep 5
done

FAULT_HTTP=$(curl -sS --max-time 10 \
  -o /tmp/wall-i2-fault-route.html -w '%{http_code}' \
  "https://$ROUTE/" 2>/dev/null)

{
  echo "=== Fault observations: $(date -u) ==="
  echo "Nonexistent database error found=$DIAGNOSED"
  echo "Route HTTP during faulty rollout=$FAULT_HTTP"
  echo "This Route result may remain 200 because maxUnavailable=0 keeps old Pods available; record the actual result."
  echo "DB Service selector during fault:"
  oc get service wall-db -o jsonpath='{.spec.selector}{"\n"}'
  echo "DB endpoints during fault:"
  oc get endpoints wall-db
  echo "Web Pods during fault:"
  oc get pods -l app=wall-web -o wide
  echo "New Pod names:"
  cat /tmp/wall-i2-new
  echo "New Pod logs:"
  cat /tmp/wall-i2-logs
} >> "$EV" 2>&1

echo "=== Repair DB_NAME and restart: $(date -u) ===" >> "$EV"
if ! oc patch configmap wall-config --type=merge \
    -p '{"data":{"DB_NAME":"walldb"}}' >> "$EV" 2>&1; then
  echo "CRITICAL: manual ConfigMap repair required"
  exit 1
fi

oc rollout restart deployment/wall-web >> "$EV" 2>&1
if ! oc rollout status deployment/wall-web --timeout=420s >> "$EV" 2>&1; then
  echo "Recovery rollout failed; automatic recovery will be attempted."
  exit 1
fi
FAULT=0

RECOVERED=0
for i in $(seq 1 60); do
  if curl -fsS --max-time 8 "https://$ROUTE/" \
      -o /tmp/wall-i2-recovered.html 2>/dev/null &&
     grep -q 'THE WALL_ v2' /tmp/wall-i2-recovered.html &&
     grep -q 'persist-20261222T191933Z-1' /tmp/wall-i2-recovered.html &&
     grep -q 'persist-20261222T191933Z-2' /tmp/wall-i2-recovered.html &&
     grep -q 'persist-20261222T191933Z-3' /tmp/wall-i2-recovered.html; then
    RECOVERED=1
    break
  fi
  sleep 3
done

MSG="incident2-recovered-$RUN_ID"
CODE=$(curl -sS -L --max-time 30 \
  -o /tmp/wall-i2-recovered-post.html -w '%{http_code}' \
  --data-urlencode "author=Fiktiv Incident" \
  --data-urlencode "message=$MSG" \
  "https://$ROUTE/post" 2>/dev/null)

WRITE_OK=0
if [ "$CODE" = "200" ] &&
   grep -Fq "$MSG" /tmp/wall-i2-recovered-post.html; then
  WRITE_OK=1
fi

{
  echo "=== Repaired state: $(date -u) ==="
  oc get configmap wall-config -o jsonpath='{.data}{"\n"}'
  echo "route_recovered_with_previous_data=$RECOVERED"
  echo "post_message=$MSG final_http=$CODE write_verified=$WRITE_OK"
  oc get deployment wall-web -o jsonpath='{.status.replicas} total/{.status.readyReplicas} ready/{.status.updatedReplicas} updated/{.status.availableReplicas} available{"\n"}'
  oc get pods -l app=wall-web -o wide
  grep -E '<h1>|persist-20261222T191933Z-' \
    /tmp/wall-i2-recovered.html 2>/dev/null
  grep -F "$MSG" /tmp/wall-i2-recovered-post.html 2>/dev/null
} >> "$EV" 2>&1

echo "Evidence saved: $EV"
tail -n 100 "$EV"

if [ "$RUNNING_NAME" = "walldb" ] &&
   [ "$DIAGNOSED" = "1" ] &&
   [ "$RECOVERED" = "1" ] &&
   [ "$WRITE_OK" = "1" ]; then
  echo "Expected startup diagnosis, ConfigMap behaviour and recovery were captured."
else
  echo "Not every expected observation matched. Inspect evidence before continuing."
  exit 1
fi
