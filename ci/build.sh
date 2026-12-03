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

# 驱动变体：none=核显/AMD/Intel，580=GTX 1080 及更老，620=GTX 16xx/RTX
case "${V:?V is not set}" in
  none) SUFFIX="" ;;
  580)  SUFFIX="-nvidia-580" ;;
  620)  SUFFIX="-nvidia-620" ;;
  *) echo "unknown driver variant: $V" >&2; exit 1 ;;
esac

NAME="$(echo "$D" | tr 'A-Z' 'a-z')"
OWNER="$(echo "${GITHUB_REPOSITORY%%/*}" | tr 'A-Z' 'a-z')"
IMG="ghcr.io/$OWNER/fedora-atomic-desktops-$NAME$SUFFIX"

# actions/checkout 把 token 写进了本仓库的 git 配置，从那里取，避免在 YAML 里出现表达式
AUTH="$(git config --get http.https://github.com/.extraheader)"
CRED="$(printf '%s' "${AUTH##*basic }" | base64 -d)"
TOKEN="${CRED#x-access-token:}"
printf '%s' "$TOKEN" | podman login ghcr.io -u "$GITHUB_ACTOR" --password-stdin

# source 标签让 ghcr 把包自动挂到仓库名下，权限和可见性跟着仓库走
podman build \
  --build-arg "ENVIRONMENT=$ENVGRP" \
  --build-arg "DRIVER=$V" \
  --label "org.opencontainers.image.source=https://github.com/$GITHUB_REPOSITORY" \
  --label "org.opencontainers.image.title=fedora-atomic-desktops-$NAME$SUFFIX" \
  -t "$IMG:latest" -f Containerfile .

podman push "$IMG:latest"
podman push "$IMG:latest" "docker://$IMG:$(TZ=Asia/Shanghai date +%Y%m%d)-$GITHUB_RUN_NUMBER"

podman images
