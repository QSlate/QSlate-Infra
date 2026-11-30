# QSlate Infra

Kubernetes infrastructure for QSlate: the k3s manifests, the deploy scripts and the server setup.
No application code here: it lives in [QSlate-Back](https://github.com/QSlate/QSlate-Back) (Go services) and [QSlate-Front](https://github.com/QSlate/QSlate-Front) (Next.js).

## Architecture

A single-node k3s cluster runs everything. **There is no server right now:** the Oracle Cloud
account was terminated by Oracle on 2026-10-30 (no reason given, no appeal), so the next host is
to be decided. Until then, run the whole stack on your machine (see [Run it locally](#run-it-locally));
nothing in `k8s/` depends on Oracle.

```
Browser
  └── Traefik (built into k3s, ports 80/443)
        ├── /            → frontend  (Next.js, :3000)
        └── /qslate/v1/* → gateway   (Go: JWT, CORS, rate limit, routes.json, :8080)
                              ├── auth         ──┐
                              ├── workspace    ──┤
                              ├── widgets      ──┼── postgres (one server, one database per service)
                              ├── strategy     ──┤
                              │     └── strategy-analyzer (Python, compiles strategy code, never runs it)
                              └── marketplace  ──┘
```

All QSlate services are Go on port 8080, except `strategy-analyzer` (Python). The calls between
services follow `QSlate-Back/docker-compose.yml`; the exact graph is at the top of
`k8s/base/networkpolicies.yaml`.

- Only Traefik is reachable from the internet. Everything else is a ClusterIP Service.
- In each environment, NetworkPolicies deny all traffic, then allow only the paths above (see `k8s/base/networkpolicies.yaml`).
- Every pod runs as non-root, read-only filesystem, no capabilities, seccomp `RuntimeDefault`. The namespace enforces Pod Security `restricted`.
- Images are tagged with the git commit SHA, never `latest`.

Backtests are not deployed yet. `QSlate-Back/simulator` is the job image (one Kubernetes Job per run),
but no service launches it yet.

## Layout

```
oracle/                  VM creation (OCI CLI) and first-boot setup (cloud-init), see oracle/README.md
k8s/base/                every component, without environment-specific values
k8s/components/mailpit/  test inbox, used by local and staging
k8s/overlays/local/      namespace qslate-local, environment ConfigMap
k8s/overlays/staging/    namespace qslate-staging, quota, environment ConfigMap
scripts/local-cluster.sh   k3s in Docker on your machine: up, deploy, down
scripts/create-secrets.sh  generates an environment's Secrets in the cluster (nothing on disk)
scripts/deploy.sh          deploys an overlay with explicit image tags
```

## Environments

| Env | Namespace | Deployed | Data |
|---|---|---|---|
| local | `qslate-local` on your machine (`scripts/local-cluster.sh`) | on demand | fake data only |
| staging | `qslate-staging` on the server (none right now) | from `main` | fake data only |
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

Until QSlate-Front adds `output: "standalone"` to `next.config.ts`, its image does not build and
`deploy` stops there. Workaround: build the front image yourself from a patched copy, then pass its
tag with `FRONT_TAG=<tag> ./scripts/local-cluster.sh deploy` (`BACK_TAG` works the same way).

To rebuild after a code change, run `deploy` again (images are tagged `local-<commit>`, plus
`-dirty` with uncommitted changes). `./scripts/local-cluster.sh down` deletes everything.

QSlate-Back's end-to-end tests run against it (they call the gateway directly):

```bash
kubectl -n qslate-local port-forward svc/gateway 18080:8080 &
kubectl -n qslate-local port-forward svc/mailpit 8025 &
cd ../QSlate-Back && API_BASE_URL=http://localhost:18080 MAILPIT_URL=http://localhost:8025 make test-e2e
```

## Access (when there is a server)

You need the VM's SSH key from the infra owner. Never commit or share keys or the kubeconfig.

```bash
# Shell on the VM
ssh -i ~/.ssh/<vm key> ubuntu@<VM_PUBLIC_IP>

# kubectl from your machine: the k3s API (6443) is never public, go through SSH
ssh -i ~/.ssh/<vm key> -f -N -L 16443:127.0.0.1:6443 ubuntu@<VM_PUBLIC_IP>
export KUBECONFIG=~/.kube/qslate-oracle.yaml   # server: https://127.0.0.1:16443
kubectl get nodes

# Staging in your browser (no domain yet): http://localhost:8080
ssh -i ~/.ssh/<vm key> -f -N -L 8080:127.0.0.1:80 ubuntu@<VM_PUBLIC_IP>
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
| `<service>-db` (auth, workspace, widgets, strategy, marketplace) | that service | `DATABASE_URL` |
| `auth-jwt-private` | auth only | Ed25519 private key that signs the JWTs |
| `auth-jwt-public` | gateway, workspace, widgets, strategy, marketplace | matching public key |

The script never overwrites an existing Secret. Rotation is a deliberate, documented operation (to be written in `docs/runbook.md`).

## Not done yet

- Images: QSlate-Back's CI does not publish `gateway`, `auth`, `workspace`, `widgets`, `strategy`, `strategy-analyzer`, `marketplace` (amd64 + arm64) yet, and QSlate-Front's image does not build (`output: "standalone"` missing in `next.config.ts`, and the API URL must become same-origin). It also has no `.dockerignore`, so the build copies the local `node_modules` and `.env*` files.
- Domain and HTTPS. Until then, staging is only reachable through the SSH tunnel and the VCN security list only opens port 22.
- Backtest Jobs (simulator), object storage.
- `strategy-analyzer`: docker-compose limits it to 32 processes; Kubernetes has no per-pod equivalent (node-wide kubelet `podPidsLimit`).
- Backups, monitoring, VPN for team access, prod overlay.

## Related repos

- [QSlate-Back](https://github.com/QSlate/QSlate-Back): Go gateway and services, Python backtest engine.
- [QSlate-Front](https://github.com/QSlate/QSlate-Front): Next.js dashboard.
