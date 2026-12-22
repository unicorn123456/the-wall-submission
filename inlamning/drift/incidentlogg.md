# Incident Log

## Incident A - Cluster API Disconnect (Observed)
Time: Nov 27, ~16:30
Symptom: oc whoami / oc get pods -> "Unable to connect to the server: EOF"
Hypothesis: Workstation network disconnect or cluster API endpoint failure.
Evidence: curl -k https://api.lab.example.com:6443 succeeds TLS handshake; oc fails consistently. kubeconfig correct.
Action: Saved all manifest and code files locally. Built image v2 (ID 48c1c...). Documented in README and report.
Verification: Not resolved at submission; will verify with instructor.
Prevention: Always verify oc login before deployment; maintain local backups of manifests.

## Incident B - Image Registry Auth (Observed)
Time: Nov 27
Symptom: podman push -> "authentication required"
Evidence: Image built successfully (48c1c50681cd), registry requires login.
Action: Document registry reference; pull secret can be configured if private.
Prevention: Verify registry credentials before push; use public registry or configure imagePullSecrets.

## Planned Test: DB Service Selector (Not executed due to disconnect)
Plan: Patch svc wall-db selector to wrong label; verify web /health remains 200 but DB access gives 503; repair selector.
