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
  -t "$IMG:$TAG" -t "$IMG:latest" \
  -f Containerfile.nvidia .

# 先推不可变 tag，再推 latest：latest 永远指向一个已经完整发布出去的版本
podman push "$IMG:$TAG"
podman push "$IMG:latest"

podman images
