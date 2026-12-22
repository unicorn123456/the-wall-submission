# Verification protocol — The Wall

All times are UTC on 2026-12-22. “Actual” below describes only the saved observations. Open evidence gaps are listed after the table; this document does not by itself claim that every requirement A–H is complete.

| Test | UTC time | Command and access path | Expected | Actual | Evidence file |
|---|---|---|---|---|---|
| V1 build/images | 18:59:22 | `podman images`; running-Pod `imageID`; dependency inspection inside web container | Own v1/v2 images, running image ID and documented dependencies | Local v1 `d44ee6e1e083`, v2 `a11f44fcc3b0`; running v2 digest `sha256:98acc187...`; Python 3.11.18, Flask 3.0.0, psycopg 3.1.18, Gunicorn 21.2.0 | `bevis/v1-v4-baseline.txt` |
| V1 empty-DB startup | Approximately 18:05 | `oc logs deployment/wall-db --tail=80` on the initial empty PVC | PostgreSQL initializes and application can create `messages` | Initialization and PostgreSQL 16.15 readiness were observed in terminal output, but that output has not yet been archived as a separate evidence file | **Evidence gap — original terminal output not yet saved** |
| V1 final resources | 20:24:36 | `oc get pods`, Deployment/ConfigMap/Service/PVC inspection | Working v2 and required resources after all tests | One Ready DB Pod, two Ready web Pods, v2 image, `DB_NAME=walldb`, correct selector and Bound PVC | `bevis/final-state.txt` |
| V2 verified HTTPS | 20:37:30 | Browser-independent `curl` through the Route | Successful certificate-verified HTTPS | `/health` returned 200 without `-k` | `bevis/v2-traffic.txt` |
| V2 HTTP redirect | 20:37:30 | `curl http://$ROUTE/` | HTTP redirects to HTTPS | HTTP 302 with an HTTPS `redirect_url` | `bevis/v2-traffic.txt` |
| V2 write/read | 20:37:30 | POST through Route, follow redirect, grep unique message | Redirect followed and unique message visible | Final HTTP 200; `v2-check-20261222T203730Z` returned in HTML; page showed v2 and `Database: wall-db` | `bevis/v2-traffic.txt` |
| V3 web → DB | 18:42:44 | New psycopg connection from web Deployment using application configuration | SQL query succeeds | `messages= 1` | `bevis/v3-network.txt` |
| V3 client → web | 18:42:44 | Temporary differently labelled client → `wall-web` Service, five-second timeout | Web remains reachable | HTTP 200 and JSON health response | `bevis/v3-network.txt` |
| V3 client → DB | 18:42:44 | Same client → `wall-db`:5432, five-second timeout | Direct connection is blocked | `TimeoutError: timed out`; nonzero exit was the expected blocked result | `bevis/v3-network.txt` |
| V4 runtime identity | 18:59:22 | `oc exec ... -- id` in web and DB | Non-root operation | Both returned UID `1001330000`; GID 0 group membership was also recorded and must not be misreported as UID 0 | `bevis/v1-v4-baseline.txt` |
| V4 security fields | 18:59:22 | Inspect Pod and container security contexts | Non-root, no privilege escalation, dropped capabilities, seccomp | `runAsNonRoot:true`, `RuntimeDefault`, `allowPrivilegeEscalation:false`, `capabilities.drop:["ALL"]` | `bevis/v1-v4-baseline.txt` |
| V4 configuration references | 20:42:44 | Inspect Deployment environment references without printing Secret values | Correct ConfigMap/Secret mapping | Web uses ConfigMap for DB_HOST/DB_PORT/DB_NAME and Secret for DB_USER/DB_PASSWORD; DB maps the same Secret/ConfigMap values to PostgreSQL variables | `bevis/v1-v4-baseline.txt` final supplement |
| V5 password rotation | 19:19:35–19:31:31 | `ALTER ROLE`, Secret update, web rollout restart; new connections through web Pod → Service DNS | Old password rejected, new accepted, application recovered | Old password exit 1 with `password authentication failed`; new password exit 0 and `connected_as=walluser`; previous messages readable; new write HTTP 200 and SQL count 1 | `bevis/v5-password-rotation.txt` |
| V5 test-method correction | 19:27:04 | Compare invalid loopback test with Service-DNS test | Authentication tested on the actual non-loopback path | Initial loopback test was invalid because `trust` preceded SCRAM; corrected Service-DNS results are authoritative | `bevis/v5-password-rotation.txt` |
| V6 three messages/SQL | 19:19:34 | Three unique HTTPS POSTs and SQL query | Three messages stored | Three POST/readbacks returned 200; SQL count 3 | `bevis/v6-persistence.txt` |
| V6 DB Pod replacement | 19:31:32 onward | Record UIDs, delete only DB Pod, wait for replacement | New Pod UID, same PVC UID and data | Pod UID changed from `2abd94a8...` to `66cf3517...`; PVC UID remained `b155da75...`; SQL count remained 3 | `bevis/v6-persistence.txt` |
| V6 shared web data | 19:31–19:35 | Restart web and query each new web Pod | New web Pods read the same messages | Both new web Pods returned `True` for all three markers; Route later showed v2 and the messages | `bevis/v6-persistence.txt` and subsequent final check |
| V6 harness note | After test | Inspect script exit | No hidden test failure | After both new Pods passed, the loop mistakenly targeted an old completed Pod; this harness error is documented | `bevis/v6-persistence.txt` appended note |
| V7 baseline | 18:44 onward | `oc get/describe hpa`; `oc adm top pods` | Metrics available and two replicas | HPA `ScalingActive=True`; baseline approximately 2–3m CPU and 66–73Mi per web Pod | `bevis/v7-baseline.txt` |
| V7 controlled load | 18:59:25–19:08:53 | Service-internal GET `/`; phases 2/4/8 clients for 45/45/60 seconds; five-second request timeout | Bounded load and observed 2 → 3 → 2 | 5,495 successful requests, 0 failures; 2 total/2 ready → 3 total/3 ready → 2 total/2 ready; CPU reached 160% of request; HPA logged both rescale events | `bevis/v7-loadtest.txt` |
| V8 source difference | 19:39 onward | `diff -u` temporary v1 source against submitted v2 | Small visible release difference | Only title and H1 version markers differed | `bevis/v1-v2-source.diff` |
| V8 v1/v2 rollout | 19:39–20:00 | Controlled `oc set image` and Route verification | Both versions work and retain data | Fresh verification showed v1 `<h1>THE WALL_</h1>` and v2 `<h1>THE WALL_ v2</h1>`, with previous messages | `bevis/v8-release-rollback.txt` |
| V8 invalid image | Approximately 19:52 | Set nonexistent tag `invalid-20261222T195207Z`; inspect rollout and Pod events | Rollout stalls because image cannot be pulled | Rollout exit 1 after timeout; new Pod `ImagePullBackOff`; two previous v2 Pods remained Ready | `bevis/v8-release-rollback.txt` |
| V8 rollback/write | 20:00–20:01 | Roll back to saved revision 5 and POST a new message | Working v2, previous data and new write | Image returned to `:v2`; previous messages present; `after-rollback-20261222T200045Z` returned HTTP 200 and was visible | `bevis/v8-release-rollback.txt` |
| V9 Incident 1 | 20:05:53–20:06:39 | Wrong DB Service selector; direct Pod port-forward; repair selector | `/health` 200, `/` 503, readiness affected without container restart, then recovery | Both existing Pods showed 200/503; DB endpoints `<none>`; restartCount stayed 0; selector repair restored data and writing | `bevis/v9-incident1-service-selector.txt` |
| V9 Incident 2 | 20:11:32–20:14:30 | Wrong DB_NAME, observe old process, restart, inspect logs, restore and restart | Old process retains value; new process fails initialization; recovery after correction | Old process used `walldb`; new logs reported nonexistent DB and RuntimeError; DB endpoints stayed healthy; recovery read/write succeeded | `bevis/v9-incident2-db-name.txt` |
| V9 teacher incident | Pending | Jonas’s 20-minute camera incident pass | Unexpected fault diagnosed and repaired | **Not yet performed/documented** | To be added after the meeting |
| V10 controlled recreation | 20:20:44–20:21:20 | Stop writers, delete listed app resources, preserve Secret/PVC, recreate DB then web | Same Secret/PVC and rows; working v2 and new write | Secret and PVC UIDs unchanged; DB Pod UID changed; all 9 prior rows identical with matching SHA-256 hashes; new message HTTP 200, SQL count 1 and Route readback | `bevis/v10-recreation.txt` |
| V10 final state | 20:24:36 | Read-only Pod/HPA/Route/PVC/configuration checks | Stable final application | Two Ready web Pods, one Ready DB Pod, HPA 2 replicas at 3%/50%, working v2 and previous messages | `bevis/final-state.txt` |

## Open items before claiming completion

1. Archive or repeat the empty-database initialization evidence for V1.
2. Confirm that Jonas can pull both web images; explicitly confirm Quay Public visibility.
3. Review all manifests and remove draft test harnesses that are not intended as reproducible instructions.
4. Complete README, runbook, incident log, this protocol and the 4–6-page PDF report.
5. Document Jonas’s unexpected incident after the booked exercise.
6. Backup/restore is proposed, not tested; do not describe it as implemented.
7. The final application must remain working v2 with no test clients, load generators or intentional faults.
