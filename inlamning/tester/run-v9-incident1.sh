#!/bin/bash
set -uo pipefail

cd "$(dirname "$0")/../.." || exit 1
mkdir -p inlamning/tester/bevis

EV=inlamning/tester/bevis/v9-incident1-service-selector.txt
RUN_ID=$(date -u +%Y%m%dT%H%M%SZ)
ROUTE=$(oc get route wall-web -o jsonpath='{.spec.host}')
FAULT=0
PF=""

cleanup() {
  if [ -n "${PF:-}" ]; then
    kill "$PF" >/dev/null 2>&1 || true
  fi
  if [ "${FAULT:-0}" = "1" ]; then
    oc patch service wall-db --type=merge \
      -p '{"spec":{"selector":{"app":"wall-db"}}}' \
      >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

restarts() {
  while read -r P; do
    oc get pod "$P" -o jsonpath='{.metadata.name}{" restarts="}{.status.containerStatuses[0].restartCount}{"\n"}' 2>&1
  done < /tmp/wall-i1-pods
}

SELECTOR=$(oc get svc wall-db -o jsonpath='{.spec.selector.app}')
if [ "$SELECTOR" != "wall-db" ]; then
  echo "STOP: unexpected original DB selector: $SELECTOR"
  exit 1
fi

if ! curl -fsS --max-time 10 "https://$ROUTE/health" >/dev/null; then
  echo "STOP: baseline /health is not healthy"
  exit 1
fi
if ! curl -fsS --max-time 10 "https://$ROUTE/" | grep -q 'THE WALL_ v2'; then
  echo "STOP: baseline application read is not healthy"
  exit 1
fi

oc get pods -l app=wall-web --field-selector=status.phase=Running \
  -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' |
  sort > /tmp/wall-i1-pods

if [ ! -s /tmp/wall-i1-pods ]; then
  echo "STOP: no running web Pods found"
  exit 1
fi

{
  echo "=== Incident 1 baseline: $(date -u) ==="
  echo "Run ID: $RUN_ID"
  echo "Planned fault: wall-db Service selector selects no database Pods."
  echo "Hypotheses to distinguish: DB Pod failure, NetworkPolicy failure, or Service selector/endpoints failure."
  echo "Original selector:"
  oc get service wall-db -o jsonpath='{.spec.selector}{"\n"}'
  echo "Original DB endpoints:"
  oc get endpoints wall-db || true
  echo "Original web Pods:"
  oc get pods -l app=wall-web -o wide
  echo "Original restart counts:"
  restarts
} > "$EV" 2>&1

restarts > /tmp/wall-i1-restarts-before

echo "=== Introduce fault: $(date -u) ===" >> "$EV"
if ! oc patch service wall-db --type=merge \
    -p '{"spec":{"selector":{"app":"wall-db-incident1"}}}' >> "$EV" 2>&1; then
  echo "Could not introduce fault"
  exit 1
fi
FAULT=1

ALL_NOT_READY=0
for i in $(seq 1 24); do
  STILL_READY=0
  while read -r P; do
    R=$(oc get pod "$P" \
      -o jsonpath='{.status.containerStatuses[0].ready}' 2>/dev/null)
    [ "$R" = "true" ] && STILL_READY=1
  done < /tmp/wall-i1-pods

  if [ "$STILL_READY" = "0" ]; then
    ALL_NOT_READY=1
    break
  fi
  sleep 5
done

EXPECTED=1
[ "$ALL_NOT_READY" = "1" ] || EXPECTED=0

{
  echo "=== Fault observations: $(date -u) ==="
  echo "all_original_web_pods_not_ready=$ALL_NOT_READY"
  echo "Fault selector:"
  oc get service wall-db -o jsonpath='{.spec.selector}{"\n"}'
  echo "DB endpoints during fault:"
  oc get endpoints wall-db || true
  echo "Web endpoints during fault:"
  oc get endpoints wall-web || true
  echo "Web Pods during fault:"
  oc get pods -l app=wall-web -o wide
  echo "Restart counts during fault:"
  restarts
} >> "$EV" 2>&1

# Compare /health and / directly on up to two existing web Pods.
N=0
while read -r P; do
  N=$((N+1))
  [ "$N" -le 2 ] || break
  PORT=$((18080+N))

  oc port-forward "pod/$P" "${PORT}:8080" \
    > "/tmp/wall-i1-pf-$P.log" 2>&1 &
  PF=$!
  sleep 2

  HC=$(curl -sS --max-time 5 \
    -o "/tmp/wall-i1-$P-health.txt" -w '%{http_code}' \
    "http://127.0.0.1:$PORT/health" 2>/dev/null)
  HCRC=$?

  RC=$(curl -sS --max-time 8 \
    -o "/tmp/wall-i1-$P-root.txt" -w '%{http_code}' \
    "http://127.0.0.1:$PORT/" 2>/dev/null)
  RCRC=$?

  {
    echo "--- Direct port-forward test: pod=$P port=$PORT ---"
    echo "health_exit=$HCRC health_http=$HC"
    cat "/tmp/wall-i1-$P-health.txt" 2>/dev/null || true
    echo
    echo "root_exit=$RCRC root_http=$RC"
    head -c 300 "/tmp/wall-i1-$P-root.txt" 2>/dev/null || true
    echo
    cat "/tmp/wall-i1-pf-$P.log"
  } >> "$EV" 2>&1

  kill "$PF" >/dev/null 2>&1 || true
  wait "$PF" >/dev/null 2>&1 || true
  PF=""

  [ "$HC" = "200" ] || EXPECTED=0
  [ "$RC" = "503" ] || EXPECTED=0
done < /tmp/wall-i1-pods

sleep 20
restarts > /tmp/wall-i1-restarts-after

{
  echo "=== Restart-count comparison after observation ==="
  echo "Before:"
  cat /tmp/wall-i1-restarts-before
  echo "After:"
  cat /tmp/wall-i1-restarts-after
  echo "Diff; empty means restartCount did not change:"
  diff -u /tmp/wall-i1-restarts-before /tmp/wall-i1-restarts-after || true
} >> "$EV" 2>&1

echo "=== Repair selector: $(date -u) ===" >> "$EV"
if ! oc patch service wall-db --type=merge \
    -p '{"spec":{"selector":{"app":"wall-db"}}}' >> "$EV" 2>&1; then
  echo "CRITICAL: manual selector repair required"
  exit 1
fi
FAULT=0

RECOVERED=0
for i in $(seq 1 60); do
  if curl -fsS --max-time 8 "https://$ROUTE/" \
      -o /tmp/wall-i1-recovered.html 2>/dev/null &&
     grep -q 'THE WALL_ v2' /tmp/wall-i1-recovered.html; then
    RECOVERED=1
    break
  fi
  sleep 3
done

DATA_OK=1
if [ -f /tmp/wall-i1-recovered.html ]; then
  for M in \
    persist-20261222T191933Z-1 \
    persist-20261222T191933Z-2 \
    persist-20261222T191933Z-3
  do
    grep -Fq "$M" /tmp/wall-i1-recovered.html || DATA_OK=0
  done
else
  DATA_OK=0
fi

MSG="incident1-recovered-$RUN_ID"
CODE=$(curl -sS -L --max-time 30 \
  -o /tmp/wall-i1-recovered-post.html -w '%{http_code}' \
  --data-urlencode "author=Fiktiv Incident" \
  --data-urlencode "message=$MSG" \
  "https://$ROUTE/post" 2>/dev/null)

WRITE_OK=0
if [ "$CODE" = "200" ] &&
   grep -Fq "$MSG" /tmp/wall-i1-recovered-post.html; then
  WRITE_OK=1
fi

{
  echo "=== Repaired state: $(date -u) ==="
  echo "route_recovered=$RECOVERED previous_data_found=$DATA_OK"
  echo "post_message=$MSG final_http=$CODE write_verified=$WRITE_OK"
  echo "Repaired selector:"
  oc get service wall-db -o jsonpath='{.spec.selector}{"\n"}'
  echo "DB endpoints after repair:"
  oc get endpoints wall-db || true
  echo "Web Pods after repair:"
  oc get pods -l app=wall-web -o wide
  echo "Restart counts after repair:"
  restarts
  echo "Recovered page markers:"
  grep -E '<h1>|persist-20261222T191933Z-' \
    /tmp/wall-i1-recovered.html 2>/dev/null || true
  grep -F "$MSG" /tmp/wall-i1-recovered-post.html 2>/dev/null || true
} >> "$EV" 2>&1

echo "Evidence saved: $EV"
tail -n 90 "$EV"

if [ "$EXPECTED" = "1" ] && [ "$RECOVERED" = "1" ] &&
   [ "$DATA_OK" = "1" ] && [ "$WRITE_OK" = "1" ]; then
  echo "Expected fault observations and recovery were captured. Write the diagnosis in the incident log."
else
  echo "Not every expected observation matched. The selector was repaired; inspect the evidence before continuing."
  exit 1
fi
