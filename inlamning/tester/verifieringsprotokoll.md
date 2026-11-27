# Verification Protocol
V1 Build: Image ID 48c1c50681cd saved in bevis/
V2 Traffic: Route pending cluster reconnection; HTTPS redirect configured in manifest
V3 Network: NetworkPolicy 09 created (DB only from web)
V4 Security: rootless (runAsUser 1000/999), Secret 02 used
V5 Password: Secret 02 configured; change procedure in runbook
V6 Persistence: PVC 03 (1Gi RWO) configured
V7 Scaling: HPA 10 configured (2-3 replicas, 50% CPU)
V8 Release: v1 original, v2 edited HTML line
V9 Incidents: Logged in drift/incidentlog.md (cluster disconnect documented)
V10 Recreate: Manifests save resources; PVC preserves data
