#!/bin/bash
set -u

cd "$(dirname "$0")/../.." || exit 1
mkdir -p inlamning/tester/bevis

BASE=inlamning/tester/bevis/v1-v4-baseline.txt
EV=inlamning/tester/bevis/v7-loadtest.txt

# Capture genuine build/runtime/security evidence. No Secret values are printed.
{
  echo "UTC: $(date -u)"
  echo "Repository commit: $(git rev-parse HEAD)"
  echo "Upstream commit: caa199b60b0218675bc2156f0dff00131d464512"
  echo "--- requirements.txt ---"
  cat inlamning/app/requirements.txt
  echo "--- local images ---"
  podman images quay.io/ikbal_ismail95/the-wall
  echo "--- running web image IDs ---"
  oc get pods -l app=wall-web -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.containerStatuses[0].imageID}{"\n"}{end}'
  echo "--- running database image IDs ---"
  oc get pods -l app=wall-db -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.containerStatuses[0].imageID}{"\n"}{end}'
  echo "--- versions inside running web container ---"
  oc exec deployment/wall-web -- python -c 'import sys,platform,importlib.metadata as m; print(sys.version); print("architecture:",platform.machine()); [print(p,m.version(p)) for p in ("Flask","psycopg","gunicorn")]'
  echo "--- runtime UIDs ---"
  oc exec deployment/wall-web -- id
  oc exec deployment/wall-db -- id
  echo "--- web securityContext ---"
  oc get deployment wall-web -o jsonpath='{.spec.template.spec.securityContext}{"\n"}{.spec.template.spec.containers[0].securityContext}{"\n"}'
  echo "--- database securityContext ---"
  oc get deployment wall-db -o jsonpath='{.spec.template.spec.securityContext}{"\n"}{.spec.template.spec.containers[0].securityContext}{"\n"}'
  echo "--- Secret metadata only ---"
  oc describe secret wall-db-secret
} > "$BASE" 2>&1

# Replace any previous load generator.
oc delete pod wall-loadgen --ignore-not-found >/dev/null 2>&1

# Temporary workload: rootless, resource-limited, maximum eight concurrent calls.
cat > /tmp/wall-loadgen.yaml <<'YAML'
apiVersion: v1
kind: Pod
metadata:
  name: wall-loadgen
  labels:
    app: wall-loadgen
    app.kubernetes.io/part-of: the-wall
spec:
  restartPolicy: Never
  activeDeadlineSeconds: 240
  automountServiceAccountToken: false
  securityContext:
    runAsNonRoot: true
    seccompProfile:
      type: RuntimeDefault
  containers:
    - name: loadgen
      image: quay.io/ikbal_ismail95/the-wall:v2
      command: ["/bin/sh", "-c"]
      args:
        - |
          python - <<'PY'
          import json
          import threading
          import time
          import urllib.request

          URL = "http://wall-web/"
          phases = [(2, 45), (4, 45), (8, 60)]

          for clients, seconds in phases:
              stop = threading.Event()
              lock = threading.Lock()
              counts = {"ok": 0, "fail": 0}

              def worker():
                  while not stop.is_set():
                      try:
                          with urllib.request.urlopen(URL, timeout=5) as response:
                              response.read()
                              code = response.status
                          with lock:
                              counts["ok" if code == 200 else "fail"] += 1
                      except Exception:
                          with lock:
                              counts["fail"] += 1

              threads = [threading.Thread(target=worker) for _ in range(clients)]
              started = time.time()
              for thread in threads:
                  thread.start()
              time.sleep(seconds)
              stop.set()
              for thread in threads:
                  thread.join(6)
              print(json.dumps({
                  "clients": clients,
                  "planned_seconds": seconds,
                  "elapsed_seconds": round(time.time() - started, 1),
                  "ok": counts["ok"],
                  "fail": counts["fail"]
              }), flush=True)
          PY
      securityContext:
        allowPrivilegeEscalation: false
        capabilities:
          drop:
            - ALL
      resources:
        requests:
          cpu: 50m
          memory: 64Mi
        limits:
          cpu: 500m
          memory: 256Mi
YAML

{
  echo "START: $(date -u)"
  oc get hpa wall-web
  oc adm top pods -l app=wall-web
  oc get pods -l app=wall-web -o wide
} > "$EV" 2>&1

oc apply -f /tmp/wall-loadgen.yaml >> "$EV" 2>&1

# Nine minutes of observations; the load itself lasts only 150 seconds.
for i in $(seq 1 54); do
  {
    echo "--- sample=$i UTC=$(date -u) ---"
    oc get hpa wall-web --no-headers 2>&1
    oc get deployment wall-web -o jsonpath='{.status.replicas} total/{.status.readyReplicas} ready{"\n"}' 2>&1
    oc adm top pods -l app=wall-web --no-headers 2>&1
  } >> "$EV"
  sleep 10
done

{
  echo "--- load generator logs ---"
  oc logs wall-loadgen 2>&1
  echo "--- final state ---"
  date -u
  oc get hpa wall-web
  oc describe hpa wall-web
  oc get pods -l app=wall-web -o wide
} >> "$EV" 2>&1

oc delete pod wall-loadgen --ignore-not-found >> "$EV" 2>&1

echo "Saved: $BASE"
echo "Saved: $EV"
echo "--- compact HPA history ---"
grep -E '^--- sample|cpu:' "$EV" | tail -n 60
echo "--- completed load phases ---"
grep '"clients"' "$EV" || true
