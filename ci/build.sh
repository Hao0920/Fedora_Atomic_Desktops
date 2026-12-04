#!/usr/bin/env bash
set -euo pipefail

# 桌面名 → comps 组名。GNOME 不叫 gnome-desktop-environment，所以这里传的是组名
case "${D:?D is not set}" in
  KDE)    ENVGRP=@kde-desktop-environment ;;
  GNOME)  ENVGRP=@workstation-product-environment ;;
  Sway)   ENVGRP=@sway-desktop-environment ;;
  Budgie) ENVGRP=@budgie-desktop-environment ;;
  COSMIC) ENVGRP=@cosmic-desktop-environment ;;
  *) echo "unknown desktop: $D" >&2; exit 1 ;;
esac

NAME="$(echo "$D" | tr 'A-Z' 'a-z')"
OWNER="$(echo "${GITHUB_REPOSITORY%%/*}" | tr 'A-Z' 'a-z')"

# 驱动变体：none 直接用上游基底，580/620 用 Containerfile.nvidia 产出的 base 镜像
case "${V:?V is not set}" in
  none) SUFFIX="";            BASE="quay.io/fedora/fedora-bootc:45" ;;
  580)  SUFFIX="-nvidia-580"; BASE="ghcr.io/$OWNER/fedora-atomic-desktops-nvidia-580-base:latest" ;;
  620)  SUFFIX="-nvidia-620"; BASE="ghcr.io/$OWNER/fedora-atomic-desktops-nvidia-620-base:latest" ;;
  *) echo "unknown driver variant: $V" >&2; exit 1 ;;
esac

IMG="ghcr.io/$OWNER/fedora-atomic-desktops-$NAME$SUFFIX"

# 不可变 tag：日期（本地时区）+ run number
TAG="$(TZ=Asia/Shanghai date +%Y%m%d)-$GITHUB_RUN_NUMBER"
CREATED="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

# actions/checkout 把 token 写进了本仓库的 git 配置，从那里取，避免在 YAML 里出现表达式
AUTH="$(git config --get http.https://github.com/.extraheader)"
CRED="$(printf '%s' "${AUTH##*basic }" | base64 -d)"
TOKEN="${CRED#x-access-token:}"
printf '%s' "$TOKEN" | podman login ghcr.io -u "$GITHUB_ACTOR" --password-stdin

# base 镜像不存在时给出可读的失败原因，而不是让 podman 抛一句看不懂的 pull 错误
if [ "$V" != none ]; then
  if ! podman pull "$BASE" >/dev/null 2>&1; then
    echo "base 镜像不可用：$BASE" >&2
    echo "先手动跑一次 build-base（V=$V），再回来构建桌面镜像" >&2
    exit 1
  fi
fi

# --pull=newer：基底 tag 浮动，每次构建跟上游 digest 走，不会用 runner 上的旧副本
podman build \
  --pull=newer \
  --build-arg "BASE=$BASE" \
  --build-arg "ENVIRONMENT=$ENVGRP" \
  --label "org.opencontainers.image.source=https://github.com/$GITHUB_REPOSITORY" \
  --label "org.opencontainers.image.title=fedora-atomic-desktops-$NAME$SUFFIX" \
  --label "org.opencontainers.image.version=$TAG" \
  --label "org.opencontainers.image.revision=$GITHUB_SHA" \
  --label "org.opencontainers.image.created=$CREATED" \
  --label "org.opencontainers.image.base.name=$BASE" \
  -t "$IMG:$TAG" -t "$IMG:latest" \
  -f Containerfile .

# 先推不可变 tag，再推 latest：latest 永远指向一个已经完整发布出去的版本
podman push "$IMG:$TAG"
podman push "$IMG:latest"

podman images
