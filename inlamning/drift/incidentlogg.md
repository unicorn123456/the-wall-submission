# Incident log — The Wall

All times below are UTC on 2026-12-22.

## Incident 1: database Service selector selects the wrong Pods

**Evidence:** `tester/bevis/v9-incident1-service-selector.txt`

### Time and planned change

- Baseline: 20:05:53
- Fault introduced: 20:05:54
- Selector repaired: 20:06:36
- Recovery observed: 20:06:39

The `wall-db` Service selector was temporarily changed from `app=wall-db` to `app=wall-db-incident1`.

### Symptoms

- The database Service had no endpoints.
- Existing web Pods changed from `1/1` to `0/1 Running`.
- Direct port-forward to each existing web Pod showed:
  - `GET /health` → HTTP 200.
  - `GET /` → HTTP 503, `Database unavailable. Check application logs.`
- Web `restartCount` remained 0.

### Hypotheses and evidence

1. **Database process failure:** considered, but the decisive observations were the changed Service selector and `<none>` endpoints.
2. **NetworkPolicy failure:** considered, but no policy change was made.
3. **Service selector/endpoint failure:** supported by the selector `{"app":"wall-db-incident1"}` and the absence of database endpoints.

Restoring only the selector, without replacing the database or changing NetworkPolicy, restored service. This strongly supported the selector diagnosis.

### Action

```bash
oc patch service wall-db --type=merge \
  -p '{"spec":{"selector":{"app":"wall-db"}}}'
```

### Verification

- Database endpoints returned.
- Route recovery returned v2 and previous messages.
- A new message returned HTTP 200 and was read back.
- The immediate snapshot caught one web Pod still `0/1` while readiness recovered; a later final-state check showed two Ready web Pods.

### Explanation and preventive improvement

Readiness controls whether a Pod receives Service traffic. It does not restart the container. Liveness controls container restart. Since `/health` does not query PostgreSQL, the existing processes remained alive while database-dependent readiness failed.

Preventive improvements: validate Service selectors against Deployment labels before applying changes, monitor missing endpoints, and require a recovery check after Service modifications.

---

## Incident 2: nonexistent database name in application configuration

**Evidence:** `tester/bevis/v9-incident2-db-name.txt`

### Time and planned change

The successful recorded run began at 20:11:32. `DB_NAME` was temporarily changed from `walldb` to `walldb_incident2_missing`.

### Symptoms and ConfigMap behaviour

Immediately after the ConfigMap change:

- ConfigMap contained `DB_NAME=walldb_incident2_missing`.
- The already-running web process still had `DB_NAME=walldb`.
- A new SQL connection from that old process still returned `current_database()=walldb`.

This proved that the running process did not automatically receive the changed environment value. A web restart was required.

After restart, new Pod logs repeatedly reported:

```text
FATAL: database "walldb_incident2_missing" does not exist
```

After 30 attempts, startup ended with:

```text
RuntimeError: Database could not be initialized
```

The new Pod had restarted once when observed.

### Hypotheses and evidence

1. **Database Service/network failure:** not supported. The selector remained `app=wall-db`, and the database endpoint remained present.
2. **Password failure:** not supported by the error text; PostgreSQL specifically reported that the database did not exist.
3. **Incorrect DB_NAME:** confirmed by the ConfigMap value and repeated new-process error messages.

The Route returned HTTP 200 during part of the faulty rollout because `maxUnavailable: 0` kept older working Pods available. This did not mean the new configuration was healthy.

### Action

Restore the correct value and restart web:

```bash
oc patch configmap wall-config --type=merge \
  -p '{"data":{"DB_NAME":"walldb"}}'

oc rollout restart deployment/wall-web
```

### Verification

- Rollout completed successfully.
- The Route returned v2 and previous messages.
- The recorded recovery write returned HTTP 200.
- An additional independent write at 20:14:30 returned HTTP 200, had one HTML match and SQL count 1.

### Explanation and preventive improvement

Unlike Incident 1, this fault affected application startup and initialization. The database itself and its Service remained available. The old process retained its original configuration until replaced.

Preventive improvements: validate DB_NAME against the intended database before rollout, inspect new-Pod logs during configuration changes, and use controlled rollouts with explicit read/write verification.

### Evidence note

Incident 2 was accidentally executed twice. The first run produced the same startup diagnosis but its final write attempt received a transient 502 during Pod termination/startup. The current evidence file contains the successful second run (`20261222T201131Z`) and the later independent write. It does not contain the complete first run.

---

## Additional test-harness observations

These are documented separately from the two required drift incidents:

- The first password test used database loopback and was invalid because loopback `trust` rules preceded SCRAM authentication. It was replaced by Service-DNS tests from a web Pod.
- The V6 verification script passed both new web Pods and then mistakenly attempted to exec into an old completed Pod.
- The first V8 script treated a transient HTTP 502 as a successful fetch because it lacked `curl --fail`. Fresh verification and manual continuation were then performed.
- These harness errors are retained in the evidence and must not be presented as clean, single-script passes.

## Jonas’s unexpected-incident pass

**Pending.** Record the introduced fault, timestamps, symptoms, alternative hypotheses, commands, decisive evidence, repair, verification and preventive improvement after the exercise. Do not write a result before it occurs.
