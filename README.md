# QSlate Infra

Kubernetes infrastructure for QSlate: the k3s manifests, the deploy scripts and the server setup.
No application code here: it lives in [QSlate-Back](https://github.com/QSlate/QSlate-Back) (Go services) and [QSlate-Front](https://github.com/QSlate/QSlate-Front) (Next.js).

## Architecture

A single-node k3s cluster runs everything, on the VM that Epitech provides for the EIP: see
[docs/server.md](docs/server.md) for its setup, access and limits. Until there is a domain and
HTTPS, nothing is public except SSH, and staging is reached through a tunnel. The same manifests
also run on your machine (see [Run it locally](#run-it-locally)).

```
Browser
  └── Traefik (built into k3s; internal until HTTPS, see docs/server.md)
        ├── /            → frontend  (Next.js, :3000)
        └── /qslate/v1/* → gateway   (Go: JWT, CORS, rate limit, routes.json, :8080)
                              ├── auth         ──┐
                              ├── workspace    ──┤
                              ├── widgets      ──┤
                              ├── strategy     ──┤
                              │     └── strategy-analyzer (Python, compiles strategy code, never runs it)
                              ├── marketplace  ──┼── postgres (TimescaleDB, one database per service, docs/databases.md)
                              ├── market-data  ──┤   (+ market-data-worker, market-data-parser)
                              └── lab          ──┤   backtest API and live WebSocket
                                    lab-worker ──┘   claims runs, starts one pod per backtest:
                                        └── namespace <env>-runs: simulator pod, gVisor, no network
```

All QSlate services are Go on port 8080, except `strategy-analyzer` and `market-data-parser` (Python). The calls between
services follow `QSlate-Back/docker-compose.yml`; the exact graph is at the top of
`k8s/base/networkpolicies.yaml`.

- Only Traefik is meant to be reachable from the internet. Until HTTPS, Traefik is internal too, so only SSH is public. Everything else is a ClusterIP Service.
- In each environment, NetworkPolicies deny all traffic, then allow only the paths above (see `k8s/base/networkpolicies.yaml`).
- Every pod runs as non-root, read-only filesystem, no capabilities, seccomp `RuntimeDefault`. The namespace enforces Pod Security `restricted`.
- Images are tagged with the git commit SHA, never `latest`.

Backtests (since 2026-12-27): `lab` queues them; `lab-worker` runs each one as a pod in the
`<env>-runs` namespace (`k8s/runs`) with the public `ghcr.io/qslate/simulator` image pinned by
digest, under gVisor (`server/gvisor`), with no network, no ServiceAccount token, and a quota.
The worker's own token can only manage pods there. Market Data serves the public datasets (BTC,
ETH, AAPL) and imports, and stores the series in TimescaleDB.

## Layout

```
docs/server.md           the server: setup from scratch, access, checks, measurements
docs/databases.md        Postgres/TimescaleDB, one database per service, backups, restore test
server/                  files installed on the server (Traefik config, gVisor, AppArmor fix)
oracle/                  former Oracle VM (account terminated on 2026-10-30), kept for reference
k8s/base/                every component, without environment-specific values
k8s/components/mailpit/  test inbox, used by local and staging
k8s/overlays/local/      namespace qslate-local, environment ConfigMap
k8s/runs/                namespace of the backtest pods: deny-all, quota, worker's Role
k8s/overlays/staging/    namespace qslate-staging, quota, environment and lab ConfigMaps, runs/
scripts/local-cluster.sh   k3s in Docker on your machine: up, deploy, down
scripts/create-secrets.sh  generates an environment's Secrets in the cluster (nothing on disk)
scripts/deploy.sh          deploys an overlay with explicit image tags
```

## Environments

| Env | Namespace | Deployed | Data |
|---|---|---|---|
| local | `qslate-local` on your machine (`scripts/local-cluster.sh`) | on demand | fake data only |
| staging | `qslate-staging` on the Epitech VM | by hand for now, later from `main` | fake data only |
| prod | `qslate-prod` on the same VM (later) | on a release tag, after approval | beta users |

## Run it locally

The same manifests as staging, on a k3s cluster inside Docker (same k3s version as the server,
Traefik, NetworkPolicies enforced). Clone QSlate-Back and QSlate-Front next to this repo.
Needs Docker, `kubectl`, `openssl`, and about 5 GB of free disk space.

```bash
./scripts/local-cluster.sh up       # ~2-5 min the first time
./scripts/local-cluster.sh deploy   # builds the images from ../QSlate-Back and ../QSlate-Front, then deploys
export KUBECONFIG=~/.kube/qslate-local.yaml
kubectl -n qslate-local get pods
```

Open http://localhost:8080 (the site, and the API under `/qslate/v1`). Emails sent by auth:
`kubectl -n qslate-local port-forward svc/mailpit 8025`, then http://localhost:8025.

To reuse images you already built, pass their tags: `BACK_TAG=<tag> FRONT_TAG=<tag> ./scripts/local-cluster.sh deploy`.

To rebuild after a code change, run `deploy` again (images are tagged `local-<commit>`, plus
`-dirty` with uncommitted changes). `./scripts/local-cluster.sh down` deletes everything.

QSlate-Back's end-to-end tests run against it (they call the gateway directly):

```bash
kubectl -n qslate-local port-forward svc/gateway 18080:8080 &
kubectl -n qslate-local port-forward svc/mailpit 8025 &
cd ../QSlate-Back && API_BASE_URL=http://localhost:18080 MAILPIT_URL=http://localhost:8025 make test-e2e
```

## Access to the server

Send your **public** SSH key to the infra owner; never commit or share private keys or the kubeconfig.
The full procedure is in [docs/server.md](docs/server.md#access). In short:

```bash
# kubectl from your machine: the k3s API (6443) is never public, go through SSH
ssh -i ~/.ssh/qslate_epitech_vm -f -N -L 16443:127.0.0.1:6443 ubuntu@178.32.152.142
export KUBECONFIG=~/.kube/qslate-epitech.yaml   # server: https://127.0.0.1:16443
kubectl get nodes

# Staging in your browser (no domain yet), then open http://localhost:8080
kubectl -n kube-system port-forward svc/traefik 8080:80
```

## Deploy an environment

First time only, create the namespace and its Secrets:

```bash
kubectl apply -f k8s/overlays/staging/namespace.yaml
./scripts/create-secrets.sh qslate-staging
```

Then, for every deploy (tags = commit SHAs of the images on GHCR):

```bash
BACK_TAG=<QSlate-Back SHA> FRONT_TAG=<QSlate-Front SHA> ./scripts/deploy.sh staging --dry-run
BACK_TAG=<QSlate-Back SHA> FRONT_TAG=<QSlate-Front SHA> ./scripts/deploy.sh staging
```

`--dry-run` makes the API server validate everything without changing anything. Without it, the script applies the overlay and waits for every rollout.

Useful commands:

```bash
kubectl -n qslate-staging get pods
kubectl -n qslate-staging logs deploy/gateway -f
kubectl -n qslate-staging port-forward svc/mailpit 8025   # emails sent by auth, http://localhost:8025
```

## Secrets

Secrets are never in this repo. `scripts/create-secrets.sh` generates them directly in the cluster:

| Secret | Used by | Content |
|---|---|---|
| `postgres` | postgres | superuser password, one password per service role |
| `<service>-db` (auth, workspace, widgets, strategy, marketplace, lab, market-data) | that service | `DATABASE_URL` |
| `auth-jwt-private` | auth only | Ed25519 private key that signs the JWTs |
| `auth-jwt-public` | gateway, workspace, widgets, strategy, marketplace | matching public key |

The script never overwrites an existing Secret; it only adds the password of a newly added database to `postgres`. Rotation is a deliberate, documented operation (to be written in `docs/runbook.md`).

## Not done yet

- Images: QSlate-Back's CI does not publish the service images yet (QSlate-Back PR #75 adds them all). Until then, images are built on your machine and copied to the server (see [docs/server.md](docs/server.md)). New GHCR packages are private by default: either make them public or give the cluster a read token. QSlate-Front's image builds since QSlate-Front PR #117.
- Live equity curve: staging still uses the simulator image of QSlate-Back main 5ed95e4, without the live point (QSlate-Back PR #88). Pin the new digest in `k8s/overlays/staging/lab.json` once it is published. The lab worker needs QSlate-Back PR #89 (Kubernetes backend).
- Domain and HTTPS. Until then, staging is only reachable through the tunnel.
- Backtests locally: the local overlay disables execution (no gVisor in the local cluster).
- Process limits: docker-compose limits `strategy-analyzer` to 32 processes and a backtest to 64. Kubernetes has no per-pod setting, only a node-wide limit (1024 per pod on the server, see [docs/server.md](docs/server.md)).
- Off-site copy of the backups (nightly backups and a weekly restore test run in the cluster, on the VM disk: [docs/databases.md](docs/databases.md)).
- Monitoring, deploys from CI, prod overlay.

## Related repos

- [QSlate-Back](https://github.com/QSlate/QSlate-Back): Go gateway and services, Python backtest engine.
- [QSlate-Front](https://github.com/QSlate/QSlate-Front): Next.js dashboard.
