# Server

QSlate runs on one VM provided by Epitech for the EIP. This page explains how it was set up
(on 2026-11-30, with these exact commands), how to reach it, and what to check after a change.

## The VM

| | |
|---|---|
| Provider | Epitech EIP virtual machine (OVH Public Cloud, region RBX-A) |
| Size | flavor d2-4: 2 vCPU, 4 GB RAM (3.7 GiB usable), 50 GB disk, amd64 |
| OS | Ubuntu 26.04 LTS (kernel 7.0) |
| Address | `178.32.152.142`, login `ubuntu` (sudo without password) |

**Budget.** The VM is paid with Epitech credits, not money. The EIP has 16 credits per month
(renewed around the 28th, valid until 2027-10-01), and this VM costs 0.0206 credits per hour,
about 15 credits per 30 days. **Do not resize it and do not create a second VM:** the credits
would run out before the renewal. The credits are shown on the EIP project page of the Epitech intranet.

What runs on it:

- k3s v1.36.5+k3s1, single node, with Traefik. Secrets are encrypted at rest, and a pod can run at most 1024 processes.
- Traefik is internal (ClusterIP Service). **Nothing is public except SSH (22).**
- The `qslate-staging` namespace (see [Deploy an environment](../README.md#deploy-an-environment)).

## Access

Each teammate has their own SSH key. Send your **public** key (`.pub`) to the infra owner, never a private key.

```bash
# Shell on the VM
ssh -i ~/.ssh/qslate_epitech_vm ubuntu@178.32.152.142

# kubectl from your machine: the k3s API (6443) is never public, go through SSH
ssh -i ~/.ssh/qslate_epitech_vm -f -N -L 16443:127.0.0.1:6443 ubuntu@178.32.152.142
export KUBECONFIG=~/.kube/qslate-epitech.yaml   # server: https://127.0.0.1:16443
kubectl get nodes

# The site (staging), then open http://localhost:8080
kubectl -n kube-system port-forward svc/traefik 8080:80
```

To add a teammate's key (the infra owner, with a key that already works):

```bash
ssh -i ~/.ssh/qslate_epitech_vm ubuntu@178.32.152.142 'cat >> ~/.ssh/authorized_keys' < their_key.pub
```

## Set it up from scratch

Run from this repo's root on your machine, in this order. Each step has a way back.

**1. Your SSH key.** Authorize it with a key that already works (the one given when the VM was created).

```bash
ssh-keygen -t ed25519 -f ~/.ssh/qslate_epitech_vm -C "qslate-infra (<your name>)"
ssh -i <existing key> ubuntu@178.32.152.142 'cat >> ~/.ssh/authorized_keys' < ~/.ssh/qslate_epitech_vm.pub
ssh -i ~/.ssh/qslate_epitech_vm ubuntu@178.32.152.142 true && echo OK
```

**2. Firewall (ufw).** Deny everything incoming except SSH. The two k3s ranges (pods and
Services) must reach the node, as the k3s docs require when ufw is on. A timer disables ufw after
10 minutes, in case SSH gets locked out; cancel it once a new connection works.

```bash
# on the VM
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw allow 22/tcp comment ssh
sudo ufw allow from 10.42.0.0/16 comment "k3s pods"
sudo ufw allow from 10.43.0.0/16 comment "k3s services"
sudo systemd-run --unit=ufw-rollback --on-active=10min /usr/sbin/ufw disable
sudo ufw --force enable
# from a NEW terminal: if SSH still works, cancel the safety net
sudo systemctl stop ufw-rollback.timer
```

Way back: `sudo ufw disable`.

**3. k3s.** Same version as `scripts/local-cluster.sh`. Bump it on purpose, in both places.

```bash
ssh -i ~/.ssh/qslate_epitech_vm ubuntu@178.32.152.142 'curl -sfL https://get.k3s.io | INSTALL_K3S_VERSION="v1.36.5+k3s1" INSTALL_K3S_EXEC="server --secrets-encryption --kubelet-arg=pod-max-pids=1024" sh -'
```

Way back: `sudo /usr/local/bin/k3s-uninstall.sh` (deletes the cluster and its data).

**4. Keep Traefik internal.** k3s applies the files of this directory at start and on every change.

```bash
ssh -i ~/.ssh/qslate_epitech_vm ubuntu@178.32.152.142 \
  'sudo tee /var/lib/rancher/k3s/server/manifests/traefik-config.yaml >/dev/null' < server/traefik-config.yaml
```

Then check **from your machine**, not from the VM. Expected: all three ports closed.

```bash
for p in 80 443 6443; do timeout 5 bash -c "</dev/tcp/178.32.152.142/$p" 2>/dev/null && echo "$p OPEN" || echo "$p closed"; done
```

**5. kubeconfig on your machine.** It is an admin credential: never commit or share it.

```bash
umask 077
ssh -i ~/.ssh/qslate_epitech_vm ubuntu@178.32.152.142 'sudo cat /etc/rancher/k3s/k3s.yaml' \
  | sed 's#https://127.0.0.1:6443#https://127.0.0.1:16443#; s#: default$#: qslate-epitech#' > ~/.kube/qslate-epitech.yaml
```

**6. Staging.** Follow [Deploy an environment](../README.md#deploy-an-environment). Until
QSlate-Back's CI publishes the images, copy images built on your machine to the VM (42 s for the
8 images on 2026-11-30):

```bash
docker save <image:tag>... | gzip -1 | ssh -i ~/.ssh/qslate_epitech_vm ubuntu@178.32.152.142 \
  'gunzip | sudo k3s ctr -n k8s.io images import -'
```

## gVisor (backtest sandbox)

Backtests run user code. Each one runs in its own pod under gVisor (`runsc`): the code talks
to a user-space kernel, not to the VM's. Installed on 2026-12-27 (gVisor release-20261226.0).

Google returns **403** to this VM for gvisor.dev and storage.googleapis.com, so the apt
repository does not work here. Download the release on your machine, check it, copy it:

```bash
U=https://storage.googleapis.com/gvisor/releases/release/latest/x86_64
curl -fsSLO $U/gvisor.tar.zstd && curl -fsSLO $U/gvisor.tar.zstd.sha512 && sha512sum -c gvisor.tar.zstd.sha512
scp -i ~/.ssh/qslate_epitech_vm gvisor.tar.zstd gvisor.tar.zstd.sha512 ubuntu@178.32.152.142:/tmp/
ssh -i ~/.ssh/qslate_epitech_vm ubuntu@178.32.152.142 'cd /tmp && sha512sum -c gvisor.tar.zstd.sha512 && sudo tar --zstd -xf gvisor.tar.zstd -C /usr/local/bin && rm gvisor.tar.zstd*'
```

Then declare the runtime to k3s's containerd (k3s renders its config from this template at
start; running pods are not restarted) and create the RuntimeClass:

```bash
ssh -i ~/.ssh/qslate_epitech_vm ubuntu@178.32.152.142 \
  'sudo tee /var/lib/rancher/k3s/agent/etc/containerd/config-v3.toml.tmpl >/dev/null && sudo systemctl restart k3s' \
  < server/gvisor/config-v3.toml.tmpl
kubectl apply -f server/gvisor/runtimeclass.yaml
```

Check: a pod with `runtimeClassName: gvisor` running `uname -r` prints `4.19.0-gvisor`.
QSlate-Back's `make test-kubernetes` (services/lab) also checks the network and token isolation.

Way back: delete the template and restart k3s, then `sudo rm -r /usr/local/bin/runsc
/usr/local/bin/containerd-shim-runsc-v1 /usr/local/bin/gvisor-bin`.

Update: same steps with a newer release, then delete the backtest pods (none should be left).

## Checks

What was verified on 2026-11-30, and what to run again after a change:

| Check | Expected |
|---|---|
| `kubectl get nodes` | `qslate   Ready` |
| `sudo ufw status` on the VM | `Status: active` |
| Ports 80, 443, 6443 from outside (step 4) | all closed |
| `kubectl -n qslate-staging get pods` | all `Running` |
| QSlate-Back e2e tests through `kubectl -n qslate-staging port-forward svc/gateway 18080:8080` (see the README) | `ok` |
| A pod without the right labels tries postgres, auth, the internet | all blocked by the NetworkPolicies |
| `sudo systemctl reboot`, then all of the above | SSH back in about 2 min, staging ready about 2 min later, data kept |

At boot, the Go services restart a few times while Postgres starts. That is expected.

## Pitfalls

- **ufw does not protect Kubernetes Services.** k3s publishes LoadBalancer and NodePort Services
  through iptables rules that bypass ufw: Traefik's ports 80 and 443 were public right after the
  k3s install, although ufw only allowed 22. After any change to a Service, test the ports from outside.
- **Traefik chart v40** (k3s v1.36): the Service type is `service.spec.type`. The older
  `service.type` key is silently ignored.
- **AppArmor:** on the former Oracle VM (also Ubuntu 26.04), a containerd/AppArmor bug crashed
  Postgres. It does not happen on this VM. The fix stays in `server/apparmor/` in case an update brings it back.

## Measurements

On 2026-11-30, staging idle (QSlate-Back 441998c, before `lab` and Market Data):

| | |
|---|---|
| Memory in use (`kubectl top node`) | 1.0 GiB of 3.7 GiB; all QSlate pods together about 200 MiB; 2.4 GiB available |
| CPU | 8 % (174m) |
| Disk | 5 GB of 48 GB (k3s data: 2.3 GB) |
| Largest pods | postgres 54 MiB, frontend 34 MiB, Traefik 27 MiB; each Go service 4 to 6 MiB |

On 2026-12-27, with `lab`, its worker and Market Data (QSlate-Back 47e484f: main + #88 + #89):

| | |
|---|---|
| Memory | 2.2 GiB available of 3.7 GiB; QSlate pods: postgres 125 MiB, frontend 43 MiB, each Go service under 16 MiB, parser 10 MiB at rest |
| Disk | 12 GB of 48 GB |
| One backtest, simple strategy, BTC/USDT 1h (8,740 bars) | 8.0 s from queued to completed, 7.3 s running |
| Same, AAPL 1h (1,718 bars) | 6.4 s, 6.2 s running |

About 5 s of each run is starting the gVisor pod (Python and pandas imports included), so the
dataset size barely matters for simple strategies. Measure heavier strategies before settling
the queue size, parallel runs and timeout.

## Already in place, and not done yet

Already in the Ubuntu image: SSH accepts keys only (password login disabled), and security
updates install automatically (unattended-upgrades).

Not done yet:

- fail2ban. SSH is key-only, so the ~1,500 refused SSH attempts per day are noise, not a risk.
- Public access: a domain and HTTPS, then a public Traefik Service again.
- Deploys from CI, monitoring, off-site copy of the backups (backups themselves: [databases.md](databases.md)).
