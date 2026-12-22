# Runbook — The Wall

## 1. Build and publish images

Use the exact v1/v2 commands in `README.md`.

Images:

```text
quay.io/ikbal_ismail95/the-wall:v1
quay.io/ikbal_ismail95/the-wall:v2
quay.io/kurs/postgresql:2026-10-29
```

After building, record:

```bash
podman images quay.io/ikbal_ismail95/the-wall
```

After deployment, record the actual running image ID:

```bash
oc get pods -l app=wall-web \
  -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.containerStatuses[0].imageID}{"\n"}{end}'
```

Confirm that the web repository is Public in Quay. Never commit registry credentials.

## 2. Installation and recreation

Use the explicit installation order in `README.md`.

- Fresh installation: create a new Secret and empty PVC, start the database first, wait for it, then start web.
- Recreation: preserve `wall-db-secret` and `wall-db-data`, stop web writers before stopping the database, recreate database resources first, then web resources.

Never run `oc apply -f manifests/` without reviewing the files. The Secret file is only a template.

## 3. Normal verification

```bash
oc get pods -o wide
oc rollout status deployment/wall-db --timeout=300s
oc rollout status deployment/wall-web --timeout=420s
oc get hpa wall-web

ROUTE=$(oc get route wall-web -o jsonpath='{.spec.host}')
curl -fsS "https://$ROUTE/health"
curl -fsS "https://$ROUTE/"
```

Perform a unique POST and follow the redirect. Verify the message both in HTML and with SQL.

Expected normal state:

- Two Ready web Pods and one Ready database Pod.
- Web image tag `v2`.
- `DB_NAME=walldb`.
- Database Service selector `app=wall-db`.
- PVC Bound.
- HPA minimum 2 and maximum 3. CPU can temporarily be `<unknown>` immediately after recreation.

## 4. Configuration changes

`DB_HOST`, `DB_PORT` and `DB_NAME` come from `wall-config`. Database credentials come from `wall-db-secret`.

Changing a ConfigMap or Secret does **not** change environment variables already read by a running process. Incident 2 demonstrated that an old process continued using `DB_NAME=walldb` after the ConfigMap was changed.

After an intended configuration change:

```bash
oc rollout restart deployment/wall-web
oc rollout status deployment/wall-web --timeout=420s
```

Then verify both reading and writing. Do not change production configuration merely to test restart behaviour without recording the change and recovery plan.

## 5. Database password rotation

Plan for a short interruption of database-backed reads/writes; reserve approximately two minutes and measure the actual interruption. `/health` can remain 200 because it does not query PostgreSQL.

The required sequence is:

1. Change the real PostgreSQL role password with `ALTER ROLE`.
2. Update `wall-db-secret`.
3. Restart web so new processes receive the new Secret.
4. Test old and new passwords through **web Pod → `wall-db` Service DNS → TCP 5432**.
5. Verify old messages and a new write.

A database Pod restart is not required for `ALTER ROLE` on the running server and does not itself rotate the role password.

### Important authentication-test warning

The database image’s `pg_hba.conf` contained loopback `trust` rules before the SCRAM rule. Therefore, testing with `127.0.0.1` inside the database Pod can accept an incorrect password and is not a valid password-rotation test.

Use a new connection through the Service DNS name instead:

```bash
check_pw() {
  oc exec -i deployment/wall-web -- python -c \
    'import sys,psycopg; p=sys.stdin.read().strip(); c=psycopg.connect(host="wall-db",port=5432,dbname="walldb",user="walluser",password=p,connect_timeout=5); print("connected_as="+c.execute("SELECT current_user").fetchone()[0]); c.close()'
}
```

Supply the old and new password files through standard input. The old password must fail specifically with `password authentication failed`; the new password must return `connected_as=walluser`. Do not print either password.

### Rollback

If rotation fails:

1. Restore the previous PostgreSQL role password using a database-administrative connection.
2. Restore the previous Secret value.
3. Run `oc rollout restart deployment/wall-web`.
4. Verify authentication, reading and writing.

Do not delete the PVC during password recovery. If the old password is unavailable, set a new known password through an administrative connection and update the Secret accordingly.

## 6. Database Pod restart with preserved storage

```bash
oc get pod -l app=wall-db \
  -o jsonpath='{.items[0].metadata.uid}{"\n"}'
oc get pvc wall-db-data \
  -o jsonpath='{.metadata.uid}{"\n"}'

oc delete pod -l app=wall-db
oc rollout status deployment/wall-db --timeout=300s
```

Record the new Pod UID and compare the PVC UID. It must be unchanged. Verify old messages with SQL and through the Route.

The database has one replica, `Recreate` and a ReadWriteOnce volume to avoid concurrent writers using the same database files.

## 7. Application rollback

```bash
oc rollout history deployment/wall-web
oc rollout undo deployment/wall-web --to-revision=<WORKING_REVISION>
oc rollout status deployment/wall-web --timeout=420s
```

Verify:

- The intended image and visible version.
- Previous messages.
- A new write.
- Ready Pods and HPA state.

The final delivered Deployment must describe working v2. Note that `oc rollout undo` can leave the `last-applied-configuration` annotation unchanged; review subsequent `oc apply` operations carefully.

## 8. Troubleshooting

| Symptom | Checks |
|---|---|
| `/health` returns 200 but `/` returns 503 | Database Service selector, endpoints, DB_NAME and application logs |
| Web Pods are `0/1 Running` | Readiness probe and `GET /`; this does not necessarily mean container restart |
| `restartCount` increases | Liveness/startup probe, container logs and previous container logs |
| `ImagePullBackOff` | Exact image namespace/tag, registry visibility and pull events |
| `database "... " does not exist` | ConfigMap DB_NAME and logs from newly started processes |
| Password authentication fails | Whether the real role password and Secret were changed together |
| PVC Pending with `WaitForFirstConsumer` | Start the consumer Pod; this can be normal for the storage class |
| Route returns 502 during rollout | Ready Pods, Service endpoints and rollout status before retrying |
| HPA CPU is `<unknown>` | Pod readiness and metrics availability; recheck after startup |

Useful commands:

```bash
oc get endpoints wall-db
oc get endpoints wall-web
oc logs deployment/wall-web --tail=100
oc logs deployment/wall-db --tail=100
oc describe pod -l app=wall-web
oc describe hpa wall-web
```

## 9. Backup and restore — proposed, not tested

A PVC does not protect against accidental PVC deletion, volume loss or corruption. Add scheduled PostgreSQL dumps using `pg_dump`, store them separately from the PVC, restrict access, define retention and regularly test restoration into an isolated empty database.

Do not claim that backup/restore was implemented unless it is actually tested.

## 10. Separate empty-PVC test

Perform this in a disposable project or another isolated environment so the submission data is not endangered:

1. Create a new Secret and a new empty PVC; record that its UID differs from the preserved submission PVC.
2. Install the database and web resources using the fresh-installation order.
3. Inspect database logs for `initdb` and successful startup.
4. Confirm that web startup creates `messages`.
5. Write a unique message and verify it with SQL.
6. Save the logs, PVC UID and verification output.
7. Remove the disposable resources after collecting evidence.

Do not delete or overwrite the existing submission PVC for this test.
