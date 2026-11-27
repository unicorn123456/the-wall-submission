# Runbook - The Wall

## Build
podman build -t quay.io/ikbalismail95/the-wall:v2 -f app/Containerfile app/
podman push quay.io/ikbalismail95/the-wall:v2

## Install
oc project ikbal-ismail95
oc apply -f manifests/

## Verify
curl -k -L https://$(oc get route wall-web -o jsonpath='{.spec.host}')/
oc logs deployment/wall-web --tail=20

## Password Change
oc patch secret wall-db-secret -p '{"stringData":{"DB_PASSWORD":"NewPass"}}'
oc rollout restart deployment/wall-db
oc rollout restart deployment/wall-web

## Rollback
oc rollout undo deployment/wall-web --to-revision=<N>

## Troubleshoot Cluster Disconnect
Check: export KUBECONFIG=/home/student/.auth/lab-kubeconfig
If EOF: save error logs, inform instructor (Jonas), apply manifests upon restoration.
