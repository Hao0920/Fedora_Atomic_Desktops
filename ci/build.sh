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

# chunkah：按 digest 固定，避免上游 latest 漂移把构建结果带偏（当前对应 2026-10 的构建）
CHUNKAH="quay.io/coreos/chunkah@sha256:71e593421c5de7dcc7c8c5c50e98d3bac572055a76f399f61a491d123c20a523"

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

# 第一步：照常构建一张普通镜像，先落在本地存储里，tag 带 raw 前缀，不推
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
  -t "$IMG:raw-$TAG" \
  -f Containerfile .

# 第二步：chunkah 按文件内容重新切层。
# 镜像原来是几十层、最大一层 3.3 GB（桌面组那一层），任何改动都要整层重下；
# 切完之后同样的改动只会落到几个几十 MB 的层里。
# 配置从 podman inspect 读，labels（含 version/revision/containers.bootc）原样保留，
# 只有 created 会按 inspect 里的 Created 时间重算，所以不需要额外传 --source-date-epoch。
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
  --max-layers 256 \
  --prune /sysroot/ \
  --label ostree.commit- \
  --label ostree.final-diffid- \
  --config /chunkah-config.json \
  --output oci:/run/out/chunked

# 切完立刻删掉未切的原始镜像：它和切好的产物同时存在时，磁盘峰值会多占一整份
podman rmi "$IMG:raw-$TAG" || true

# 第三步：把切好的镜像拉回本地存储，再把 tag 指过去（raw 那个不保留）
CHUNKED="$(podman pull "oci:$OUTDIR/chunked")"
podman tag "$CHUNKED" "$IMG:$TAG" "$IMG:latest"
rm -rf "$OUTDIR" "$CFG"

# 先推不可变 tag，再推 latest：latest 永远指向一个已经完整发布出去的版本
podman push "$IMG:$TAG"
podman push "$IMG:latest"

podman images
