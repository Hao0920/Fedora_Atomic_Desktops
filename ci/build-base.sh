#!/usr/bin/env bash
set -euo pipefail

# 驱动变体：580 = GTX 1080 及更老，620 = GTX 16xx / RTX
case "${V:?V is not set}" in
  580) DRIVER=580 ;;
  620) DRIVER=620 ;;
  *) echo "unknown driver variant: $V" >&2; exit 1 ;;
esac

OWNER="$(echo "${GITHUB_REPOSITORY%%/*}" | tr 'A-Z' 'a-z')"
IMG="ghcr.io/$OWNER/fedora-atomic-desktops-nvidia-$V-base"

# chunkah：按 digest 固定，避免上游 latest 漂移把构建结果带偏
CHUNKAH="quay.io/coreos/chunkah@sha256:71e593421c5de7dcc7c8c5c50e98d3bac572055a76f399f61a491d123c20a523"

TAG="$(TZ=Asia/Shanghai date +%Y%m%d)-$GITHUB_RUN_NUMBER"
CREATED="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

# actions/checkout 把 token 写进了本仓库的 git 配置，从那里取，避免在 YAML 里出现表达式
AUTH="$(git config --get http.https://github.com/.extraheader)"
CRED="$(printf '%s' "${AUTH##*basic }" | base64 -d)"
TOKEN="${CRED#x-access-token:}"
printf '%s' "$TOKEN" | podman login ghcr.io -u "$GITHUB_ACTOR" --password-stdin

podman build \
  --pull=newer \
  --build-arg "DRIVER=$DRIVER" \
  --label "org.opencontainers.image.source=https://github.com/$GITHUB_REPOSITORY" \
  --label "org.opencontainers.image.title=fedora-atomic-desktops-nvidia-$V-base" \
  --label "org.opencontainers.image.version=$TAG" \
  --label "org.opencontainers.image.revision=$GITHUB_SHA" \
  --label "org.opencontainers.image.created=$CREATED" \
  --label "org.opencontainers.image.base.name=quay.io/fedora/fedora-bootc:45" \
  -t "$IMG:raw-$TAG" \
  -f Containerfile.nvidia .

# base 只有 ~1.8 GB，128 层就够；桌面镜像给 256，因为 KDE 一个组就带几百个包
CFG="$(mktemp)"
OUTDIR="$(mktemp -d "$PWD/.chunkah.XXXXXX")"
podman inspect "$IMG:raw-$TAG" > "$CFG"

podman run --rm \
  --mount=type=image,src="$IMG:raw-$TAG",target=/chunkah \
  -v "$CFG:/chunkah-config.json:ro" \
  -v "$OUTDIR:/run/out" \
  "$CHUNKAH" build \
  --verbose \
  --compressed \
  --max-layers 128 \
  --prune /sysroot/ \
  --label ostree.commit- \
  --label ostree.final-diffid- \
  --config /chunkah-config.json \
  --output oci:/run/out/chunked

podman rmi "$IMG:raw-$TAG" || true

CHUNKED="$(podman pull "oci:$OUTDIR/chunked")"
podman tag "$CHUNKED" "$IMG:$TAG" "$IMG:latest"
rm -rf "$OUTDIR" "$CFG"

# 先推不可变 tag，再推 latest：latest 永远指向一个已经完整发布出去的版本
podman push "$IMG:$TAG"
podman push "$IMG:latest"

podman images
