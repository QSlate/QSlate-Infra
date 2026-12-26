# Databases

How QSlate's data is stored in a cluster, backed up, and restored.

## One server, one database per service

Each environment runs **one** PostgreSQL server (`k8s/base/postgres.yaml`, a StatefulSet with
one volume). Each service has its own role and its own database, and no service can read
another's (QSlate-Back/docs/databases.md):

| Service | Role | Database | Secret with its `DATABASE_URL` |
|---|---|---|---|
| auth | `auth` | `qslate_auth` | `auth-db` |
| workspace | `workspace` | `qslate_workspace` | `workspace-db` |
| widgets | `widgets` | `qslate_widgets` | `widgets-db` |
| strategy | `strategy` | `qslate_strategy` | `strategy-db` |
| marketplace | `marketplace` | `qslate_marketplace` | `marketplace-db` |
| lab (API and worker) | `lab` | `qslate_lab` | `lab-db` |
| market-data (API and worker) | `market_data` | `qslate_market_data` | `market-data-db` |

`lab` and `market-data` are not deployed yet; their databases are ready for when they are.

The image is **TimescaleDB** (PostgreSQL 16 + the `timescaledb` extension), the same image and
digest as Market Data in `QSlate-Back/docker-compose.yml`. Market Data enables the extension in
its own database and stores its price series in a hypertable. For the other services it is
plain PostgreSQL 16.

Why one server and not one per service like docker-compose: each PostgreSQL server costs about
50 to 100 MiB of RAM at rest, and the VM has 4 GB for everything. Separate roles and databases
keep the services isolated from each other. Operators such as CloudNativePG were considered
and left out: they add a controller and more pods for features (replicas, failover) a single
node cannot use anyway.

Storage is k3s's `local-path`: a folder on the VM disk. If the VM is lost, the data is lost
with it, hence the backups.

## Adding a database for a new service

1. Add `<service>:<role>` to `DB_SERVICES` in `scripts/create-secrets.sh`, and a
   `create <role> "$<ROLE>_DB_PASSWORD"` line plus the matching env var in `k8s/base/postgres.yaml`.
2. `./scripts/create-secrets.sh <namespace>` adds the password to the existing `postgres`
   Secret and creates `<service>-db`. Existing passwords are kept.
3. `./scripts/deploy.sh <env>` restarts Postgres with the new env var, then runs the
   (idempotent) init script, which creates only what is missing.

## Backups

`k8s/base/postgres-backup.yaml`:

| What | When | Where |
|---|---|---|
| `postgres-backup`: `pg_dump` of every `qslate_*` database (custom format) + roles without passwords | every night, 03:30 Paris time | volume `postgres-backups` (3 Gi), last 7 days |
| `postgres-restore-test`: restores the latest backup into a throwaway server in its own pod, checks every database has the same tables as the dump, prints row counts | Sundays, 04:30 | nothing kept |

The restore test never touches the real server. It fails (job status `Failed`) if a backup is
missing, unreadable, or a database comes back without its tables.

Check them:

```bash
kubectl -n qslate-staging get cronjobs,jobs
kubectl -n qslate-staging logs job/<job name>
```

Run one now:

```bash
kubectl -n qslate-staging create job --from=cronjob/postgres-backup backup-now
kubectl -n qslate-staging create job --from=cronjob/postgres-restore-test restore-now
kubectl -n qslate-staging delete job backup-now restore-now   # when done
```

**Limit:** the backups are on the same disk as the data. They cover mistakes (a dropped table,
a bad migration, a broken deploy), not the loss of the VM. Next step: copy each night's
folder, encrypted with `age`, to free off-site storage (Cloudflare R2 or Backblaze B2; needs an
account, so the infra owner creates it).

## Restore for real

Not written yet on purpose: the procedure (stop the owning service, `pg_restore --clean` the
chosen dump as its role, start the service, check) goes in `docs/runbook.md` once it has been
rehearsed on staging. Until then, the weekly restore test proves the dumps are usable.
