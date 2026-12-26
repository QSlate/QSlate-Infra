#!/usr/bin/env bash
# A throwaway k3s cluster in Docker, to run QSlate on your machine with the same
# manifests as staging (overlay k8s/overlays/local). Same k3s version as the
# server, with Traefik, local-path storage and NetworkPolicies enforced.
#
# Usage:
#   ./scripts/local-cluster.sh up       start the cluster (Traefik on http://localhost:8080)
#   ./scripts/local-cluster.sh deploy   build the images from ../QSlate-Back and ../QSlate-Front,
#                                       load them into the cluster, create the Secrets, deploy
#   ./scripts/local-cluster.sh down     delete the cluster and all its data
# Then: export KUBECONFIG=~/.kube/qslate-local.yaml
#
# deploy options (environment variables):
#   BACK_DIR, FRONT_DIR   source checkouts (default: next to this repo)
#   BACK_TAG, FRONT_TAG   use images you already built with that tag instead of building
# Needs: docker, kubectl, openssl.
set -euo pipefail

NAME=qslate-local
K3S_IMAGE=rancher/k3s:v1.36.5-k3s1 # same version as oracle/cloud-init.yaml
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export KUBECONFIG="$HOME/.kube/qslate-local.yaml"

# Image name -> Dockerfile directory in QSlate-Back [-> build target].
BACK_IMAGES=(
    gateway:gateway
    auth:services/auth
    workspace:services/workspace
    widgets:services/widgets
    strategy:services/strategy
    strategy-analyzer:services/strategy/analyzer
    marketplace:services/marketplace
    lab:services/lab:api
    lab-worker:services/lab:worker
    market-data:services/market-data:api
    market-data-worker:services/market-data:worker
    market-data-parser:services/market-data/parser:runtime
)

up() {
    if docker container inspect "$NAME" >/dev/null 2>&1; then
        docker start "$NAME" >/dev/null
    else
        # --privileged: k3s runs containers and iptables inside this container.
        docker run -d --name "$NAME" --hostname "$NAME" --privileged \
            --tmpfs /run --tmpfs /var/run \
            -v "$NAME-data:/var/lib/rancher/k3s" \
            -p 127.0.0.1:6443:6443 -p 127.0.0.1:8080:80 \
            "$K3S_IMAGE" server --node-name "$NAME" >/dev/null
    fi
    echo "waiting for k3s..."
    until docker exec "$NAME" test -s /etc/rancher/k3s/k3s.yaml 2>/dev/null; do sleep 2; done
    mkdir -p "$(dirname "$KUBECONFIG")"
    (umask 077 && docker exec "$NAME" cat /etc/rancher/k3s/k3s.yaml >"$KUBECONFIG")
    kubectl config rename-context default "$NAME" >/dev/null
    until kubectl get node "$NAME" >/dev/null 2>&1; do sleep 2; done
    kubectl wait --for=condition=Ready "node/$NAME" --timeout=180s >/dev/null
    until kubectl -n kube-system get deployment traefik >/dev/null 2>&1; do sleep 3; done
    kubectl -n kube-system rollout status deployment/traefik --timeout=300s >/dev/null
    echo "ready: export KUBECONFIG=$KUBECONFIG"
}

# Tag = commit of the source, plus "-dirty" when it has uncommitted changes.
source_tag() {
    local tag
    tag="local-$(git -C "$1" rev-parse --short HEAD)"
    [ -z "$(git -C "$1" status --porcelain)" ] || tag="$tag-dirty"
    echo "$tag"
}

deploy() {
    local back_dir="${BACK_DIR:-$ROOT/../QSlate-Back}" front_dir="${FRONT_DIR:-$ROOT/../QSlate-Front}"
    local back_tag="${BACK_TAG:-}" front_tag="${FRONT_TAG:-}" images=() entry name dir target

    if [ -z "$back_tag" ]; then
        back_tag="$(source_tag "$back_dir")"
        for entry in "${BACK_IMAGES[@]}"; do
            echo "building ${entry%%:*}:$back_tag"
            IFS=: read -r name dir target <<<"$entry"
            docker build -q ${target:+--target "$target"} -t "ghcr.io/qslate/$name:$back_tag" "$back_dir/$dir" >/dev/null
        done
    fi
    if [ -z "$front_tag" ]; then
        front_tag="$(source_tag "$front_dir")"
        echo "building frontend:$front_tag"
        # Empty API URL: the browser calls /qslate/v1 on the same origin (Traefik routes it).
        docker build -q --build-arg NEXT_PUBLIC_API_URL= \
            -t "ghcr.io/qslate/frontend:$front_tag" "$front_dir" >/dev/null
    fi
    for entry in "${BACK_IMAGES[@]}"; do images+=("ghcr.io/qslate/${entry%%:*}:$back_tag"); done
    images+=("ghcr.io/qslate/frontend:$front_tag")

    echo "loading images into $NAME"
    docker save "${images[@]}" | docker exec -i "$NAME" ctr -n k8s.io images import - >/dev/null

    kubectl apply -f "$ROOT/k8s/overlays/local/namespace.yaml"
    "$ROOT/scripts/create-secrets.sh" qslate-local
    BACK_TAG="$back_tag" FRONT_TAG="$front_tag" "$ROOT/scripts/deploy.sh" local
    echo "open http://localhost:8080"
}

down() {
    docker rm -f "$NAME" >/dev/null 2>&1 || true
    docker volume rm "$NAME-data" >/dev/null 2>&1 || true
    rm -f "$KUBECONFIG"
    echo "deleted $NAME"
}

case "${1:-}" in
    up) up ;;
    deploy) deploy ;;
    down) down ;;
    *) echo "usage: $0 up|deploy|down" >&2; exit 1 ;;
esac
