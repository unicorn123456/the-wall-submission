#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/../.." || exit 1
mkdir -p inlamning/tester/bevis

EV=inlamning/tester/bevis/v8-release-rollback.txt
RUN_ID=$(date -u +%Y%m%d-%H%M%S)
ROUTE=$(oc get route wall-web -o jsonpath='{.spec.host}')
V1_IMAGE=quay.io/ikbal_ismail95/the-wall:v1
V2_IMAGE=quay.io/ikbal_ismail95/the-wall:v2
V2_REV=""
BAD_ACTIVE=0

on_exit() {
  rc=$?
  if [ "$rc" -ne 0 ] && [ "$BAD_ACTIVE" = "1" ] && [ -n "$V2_REV" ]; then
    echo "ERROR rc=$rc; attempting safety rollback to v2 revision $V2_REV" | tee -a "$EV"
    oc rollout undo deployment/wall-web --to-revision="$V2_REV" >> "$EV" 2>&1 || true
    oc rollout status deployment/wall-web --timeout=420s >> "$EV" 2>&1 || true
  fi
}
trap on_exit EXIT

fetch() {
  local out="$1" i
  for i in $(seq 1 20); do
    if curl -sS --max-time 10 "https://$ROUTE/" -o "$out" 2>/dev/null; then
      return 0
    fi
    sleep 3
  done
  return 1
}

check_data() {
  local file="$1" marker
  for marker in \
    persist-20261222T191933Z-1 \
    persist-20261222T191933Z-2 \
    persist-20261222T191933Z-3 \
    after-rotation-20261222T191933Z
  do
    grep -F "$marker" "$file" >/dev/null || {
      echo "Missing expected message: $marker"
      return 1
    }
  done
}

post_message() {
  local msg="$1" name="$2" code
  code=$(curl -sS -L --max-time 30 \
    -o "/tmp/wall-$name.html" -w '%{http_code}' \
    --data-urlencode "author=Fiktiv Release" \
    --data-urlencode "message=$msg" \
    "https://$ROUTE/post")
  [ "$code" = "200" ]
  grep -F "$msg" "/tmp/wall-$name.html" >/dev/null
  echo "message=$msg final_http=$code readback=yes" >> "$EV"
}

show_pods() {
  oc get pods -l app=wall-web -o wide
  oc get pods -l app=wall-web -o jsonpath='{range .items[*]}{.metadata.name}{" image="}{.spec.containers[0].image}{" imageID="}{.status.containerStatuses[0].imageID}{"\n"}{end}'
}

CURRENT=$(oc get deployment wall-web \
  -o jsonpath='{.spec.template.spec.containers[0].image}')
[ "$CURRENT" = "$V2_IMAGE" ] || {
  echo "STOP: expected current v2 image, found $CURRENT"
  exit 1
}

{
  echo "UTC start: $(date -u)"
  echo "Run ID: $RUN_ID"
  echo "Route: https://$ROUTE"
  echo "Initial image: $CURRENT"
  oc rollout history deployment/wall-web
} > "$EV" 2>&1

oc rollout status deployment/wall-db --timeout=240s
oc rollout status deployment/wall-web --timeout=420s
fetch /tmp/wall-v8-initial.html
grep -F 'THE WALL_ v2' /tmp/wall-v8-initial.html >/dev/null
check_data /tmp/wall-v8-initial.html

# Save the actual source difference when the temporary v1 source still exists.
if [ -f /tmp/the-wall-v1/app.py ]; then
  diff -u --label v1/app.py --label v2/app.py \
    /tmp/the-wall-v1/app.py inlamning/app/app.py \
    > inlamning/tester/bevis/v1-v2-source.diff || true
fi

echo "=== Controlled rollout to v1 ===" >> "$EV"
oc set image deployment/wall-web web="$V1_IMAGE" >> "$EV" 2>&1
oc rollout status deployment/wall-web --timeout=420s >> "$EV" 2>&1
fetch /tmp/wall-v8-v1.html
grep -F '<h1>THE WALL_</h1>' /tmp/wall-v8-v1.html >> "$EV"
! grep -q 'THE WALL_ v2' /tmp/wall-v8-v1.html
check_data /tmp/wall-v8-v1.html
echo "v1 visible; previous messages retained" >> "$EV"
post_message "release-v1-$RUN_ID" v8-v1
show_pods >> "$EV" 2>&1

echo "=== Controlled rollout back to v2 ===" >> "$EV"
oc set image deployment/wall-web web="$V2_IMAGE" >> "$EV" 2>&1
oc rollout status deployment/wall-web --timeout=420s >> "$EV" 2>&1
fetch /tmp/wall-v8-v2.html
grep -F 'THE WALL_ v2' /tmp/wall-v8-v2.html >> "$EV"
check_data /tmp/wall-v8-v2.html
grep -F "release-v1-$RUN_ID" /tmp/wall-v8-v2.html >/dev/null
echo "v2 visible; v1 and earlier messages retained" >> "$EV"
post_message "release-v2-$RUN_ID" v8-v2
show_pods >> "$EV" 2>&1

V2_REV=$(oc get deployment wall-web \
  -o jsonpath='{.metadata.annotations.deployment\.kubernetes\.io/revision}')
[ -n "$V2_REV" ]

{
  echo "Saved working v2 revision: $V2_REV"
  oc rollout history deployment/wall-web
  oc get replicasets -l app=wall-web -o jsonpath='{range .items[*]}{.metadata.name}{" revision="}{.metadata.annotations.deployment\.kubernetes\.io/revision}{" image="}{.spec.template.spec.containers[0].image}{"\n"}{end}'
} >> "$EV" 2>&1

BAD_IMAGE="quay.io/ikbal_ismail95/the-wall:missing-$RUN_ID"

# Confirm that the intentionally bad tag does not exist before using it.
set +e
podman manifest inspect "docker://$BAD_IMAGE" \
  > /tmp/wall-v8-missing-image.txt 2>&1
MISSING_RC=$?
set -e

if [ "$MISSING_RC" -eq 0 ]; then
  echo "STOP: supposedly missing image tag unexpectedly exists"
  exit 1
fi
if ! grep -Eqi 'manifest unknown|not found|404|no such manifest' \
    /tmp/wall-v8-missing-image.txt; then
  echo "STOP: could not confirm missing image; deployment was not changed"
  cat /tmp/wall-v8-missing-image.txt
  exit 1
fi

echo "=== Intentionally invalid image: $BAD_IMAGE ===" >> "$EV"
cat /tmp/wall-v8-missing-image.txt >> "$EV"
oc set image deployment/wall-web web="$BAD_IMAGE" >> "$EV" 2>&1
BAD_ACTIVE=1

set +e
oc rollout status deployment/wall-web --timeout=90s \
  > /tmp/wall-v8-bad-rollout.txt 2>&1
BAD_ROLLOUT_RC=$?
set -e

{
  echo "Expected failed rollout exit: $BAD_ROLLOUT_RC"
  cat /tmp/wall-v8-bad-rollout.txt
} >> "$EV"

[ "$BAD_ROLLOUT_RC" -ne 0 ] || {
  echo "ERROR: invalid rollout unexpectedly succeeded"
  exit 1
}

show_pods >> "$EV" 2>&1
oc describe pod -l app=wall-web > /tmp/wall-v8-bad-describe.txt 2>&1 || true
grep -Ei 'ImagePullBackOff|ErrImagePull|Failed to pull|manifest unknown|not found|Back-off pulling' \
  /tmp/wall-v8-bad-describe.txt >> "$EV" 2>&1 || true

# With maxUnavailable=0, the previous v2 Pods should normally remain available.
if curl -sS --max-time 10 "https://$ROUTE/" \
    -o /tmp/wall-v8-during-bad.html 2>/dev/null &&
   grep -q 'THE WALL_ v2' /tmp/wall-v8-during-bad.html; then
  echo "Previous v2 Route remained available during failed rollout" >> "$EV"
else
  echo "Route was not available during failed rollout; recorded as observed" >> "$EV"
fi

echo "=== Rollback to saved working v2 revision $V2_REV ===" >> "$EV"
oc rollout undo deployment/wall-web --to-revision="$V2_REV" >> "$EV" 2>&1
oc rollout status deployment/wall-web --timeout=420s >> "$EV" 2>&1
BAD_ACTIVE=0

FINAL_IMAGE=$(oc get deployment wall-web \
  -o jsonpath='{.spec.template.spec.containers[0].image}')
[ "$FINAL_IMAGE" = "$V2_IMAGE" ]

fetch /tmp/wall-v8-final.html
grep -F 'THE WALL_ v2' /tmp/wall-v8-final.html >> "$EV"
check_data /tmp/wall-v8-final.html
grep -F "release-v1-$RUN_ID" /tmp/wall-v8-final.html >/dev/null
grep -F "release-v2-$RUN_ID" /tmp/wall-v8-final.html >/dev/null
post_message "after-rollback-$RUN_ID" v8-final

{
  echo "Final image: $FINAL_IMAGE"
  echo "Rollback read/write and previous-data verification: passed"
  show_pods
  oc rollout history deployment/wall-web
  oc get hpa wall-web
  oc get route wall-web
  echo "UTC finish: $(date -u)"
} >> "$EV" 2>&1

echo "V8 script finished. Inspect $EV before marking it passed."
