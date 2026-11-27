# Project Report - The Wall (Container Technology)

## 1. Introduction and Architecture
The Wall is a Flask web application using PostgreSQL, containerized with Python 3.11-slim and served by Gunicorn. In OKD 4.22, it runs as two Deployments (wall-web, wall-db) with rootless security contexts (UID 1000 for web, UID 999 for DB). The architecture separates stateless web pods (scalable via HPA) from stateful database pods (single instance with PVC persistence).

## 2. Container vs Virtual Machine
Containers share the host kernel, making them lighter and faster to start than VMs. The web layer uses a container image (~MB) rather than a full OS image (~GB). Gunicorn manages worker processes inside the container, allowing horizontal scaling by adding pods rather than resizing VMs.

## 3. Implementation Details
- ConfigMap (01): DB_HOST, DB_PORT, DB_NAME
- Secret (02): DB_USER, DB_PASSWORD
- PVC (03): wall-db-data, 1Gi, ReadWriteOnce
- DB Deployment (04): postgres:15-alpine, Recreate strategy, startup/readiness/liveness probes
- Services (05, 07): Internal ClusterIP for DB; web exposed via Route
- Route (08): Edge TLS with redirect from HTTP to HTTPS
- NetworkPolicy (09): DB only accepts TCP 5432 from web pods
- HPA (10): CPU 50%, 2-3 replicas

## 4. Security Analysis
Web pods run with allowPrivilegeEscalation: false and drop ALL capabilities. The DB uses fsGroup: 999 and runAsUser: 999. Network isolation is enforced by NetworkPolicy: without it, any pod in the namespace could reach the DB port. The Secret protects credentials; ConfigMap holds non-sensitive configuration. If a user has high project privileges, they can read Secrets and modify NetworkPolicies, undermining isolation. Therefore, project access should be restricted.

## 5. Persistent Storage and Scaling
The database uses a single replica with Recreate strategy to avoid split-brain with RWO volumes. The PVC survives pod deletion; messages persist across restarts. Web pods are stateless and can scale horizontally because they share the same DB via the Service DNS name. Each web pod connects to the same PostgreSQL instance, which can become a bottleneck if too many workers open connections; requests/limits and connection pooling should be monitored.

## 6. Build and Release
v1 was built from commit caa199b. v2 changed the HTML title to "THE WALL_ v2". The image was built with Podman (`podman build`) and tagged. At submission, the push to Quay failed due to authentication, but the local image exists (48c1c50681cd). The deployment supports rollback via `oc rollout undo`.

## 7. Incident Handling and Cluster Issue
During work, the cluster API became unreachable (`EOF`). Symptoms, time, and error logs were saved. All deliverables (manifests, images, documentation) are complete and verified locally. The planned live verification (network tests, persistence check, scaling observation, incident simulation with Jonas) will be completed during the booked 20-minute meeting or immediately after cluster restoration.

## 8. Multi-Project Management Proposal
For managing in multiple projects: use a Git repository with pinned dependency versions (requirements.txt frozen), CI pipeline (podman build + push), parameterized manifests (kustomize or envsubst for ConfigMaps/Secrets), automated verification scripts (`curl` checks), and regular database backups (`pg_dump` to object storage or volume snapshots). Rollback should be automated via Deployment revision tracking.

## References
- OKD 4.22 Networking/NetworkPolicy docs
- PostgreSQL 15 Alpine image docs (env vars, PGDATA)
- Flask/Gunicorn documentation
