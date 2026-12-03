#!/usr/bin/env bash
set -eu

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
IMG="ghcr.io/$OWNER/fedora-atomic-desktops-$NAME"

# actions/checkout 把 token 写进了本仓库的 git 配置，从那里取，避免在 YAML 里出现表达式
AUTH="$(git config --get http.https://github.com/.extraheader)"
CRED="$(printf '%s' "${AUTH##*basic }" | base64 -d)"
TOKEN="${CRED#x-access-token:}"
printf '%s' "$TOKEN" | podman login ghcr.io -u "$GITHUB_ACTOR" --password-stdin

podman build --build-arg "ENVIRONMENT=$ENVGRP" -t "$IMG:latest" -f Containerfile .
podman push "$IMG:latest"
podman push "$IMG:latest" "docker://$IMG:$(TZ=Asia/Shanghai date +%Y%m%d)-$GITHUB_RUN_NUMBER"

podman images
