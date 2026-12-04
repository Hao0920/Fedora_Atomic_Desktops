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
  580)  SUFFIX="-nvidia-580"; BASE_REPO="ghcr.io/$OWNER/fedora-atomic-desktops-nvidia-580-base" ;;
  620)  SUFFIX="-nvidia-620"; BASE_REPO="ghcr.io/$OWNER/fedora-atomic-desktops-nvidia-620-base" ;;
  *) echo "unknown driver variant: $V" >&2; exit 1 ;;
esac

# base workflow 派发时会带上本轮 base 的不可变 tag。workflow_dispatch 的输入在事件 JSON 里，
# 从 GITHUB_EVENT_PATH 读，这样不用在 YAML 里写 ${{ }}（这条链路会改写表达式）。
# tag 形态先校验。形态只有两种合法：日期-run 号 和 run-<RUN_ID>-<ATTEMPT>。
# 填错了不硬死（手工触发时一个拼错不该浪费整轮），但必须标成未验证，见下面的 BASE_UNVERIFIED。
BASE_TAG=""
BASE_UNVERIFIED=0
if [ "$V" != none ] && [ -n "${GITHUB_EVENT_PATH:-}" ] && [ -f "${GITHUB_EVENT_PATH}" ]; then
  BASE_TAG="$(python3 -c 'import json,os;d=json.load(open(os.environ["GITHUB_EVENT_PATH"])) or {};print((d.get("inputs") or {}).get("base_tag") or "")' 2>/dev/null || true)"
  if [ -n "$BASE_TAG" ] && ! [[ "$BASE_TAG" =~ ^([0-9]{8}-[0-9]+(-[0-9]+)?|run-[0-9]+-[0-9]+)$ ]]; then
    echo "警告：base_tag 形态不对（$BASE_TAG），退回 latest；本轮标记为 base 未验证，不推 latest" >&2
    BASE_UNVERIFIED=1
    BASE_TAG=""
  fi
fi
[ -z "$BASE_TAG" ] || echo "使用指定 base：$BASE_REPO:$BASE_TAG"
# none 变体的 BASE 已经写死（上游 45），nvidia 变体才在这里拼 tag
[ "$V" = none ] || BASE="$BASE_REPO:${BASE_TAG:-latest}"

IMG="ghcr.io/$OWNER/fedora-atomic-desktops-$NAME$SUFFIX"

# chunkah：按 digest 固定，避免上游 latest 漂移把构建结果带偏（当前对应 2026-10 的构建）
CHUNKAH="quay.io/coreos/chunkah@sha256:71e593421c5de7dcc7c8c5c50e98d3bac572055a76f399f61a491d123c20a523"

# 不可变 tag：日期（本地时区）+ run number。同一次 run 重跑时补 attempt，
# 否则重跑会用同一个 tag 覆盖已经推出去的历史镜像，"不可变"就名不副实了
TAG="$(TZ=Asia/Shanghai date +%Y%m%d)-$GITHUB_RUN_NUMBER"
if [ "${GITHUB_RUN_ATTEMPT:-1}" != "1" ]; then TAG="$TAG-$GITHUB_RUN_ATTEMPT"; fi
CREATED="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

# actions/checkout 把 token 写进了本仓库的 git 配置，从那里取，避免在 YAML 里出现表达式
AUTH="$(git config --get http.https://github.com/.extraheader || true)"
# checkout 把 token 写在自己的配置（v6 起放进 RUNNER_TEMP 的凭据文件再用 include.path 引用，v7 沿用），
# 键名不变、git config 读配置时会跟随 include，所以这条路仍然有效；取不到就直接报死
case "$AUTH" in
  *basic\ *) ;;
  *) echo "取不到 checkout 写入的凭据（http.https://github.com/.extraheader 为空），检查 persist-credentials" >&2; exit 1 ;;
esac
CRED="$(printf '%s' "${AUTH##*basic }" | base64 -d)"
TOKEN="${CRED#x-access-token:}"
printf '%s' "$TOKEN" | podman login ghcr.io -u "$GITHUB_ACTOR" --password-stdin

# 夜间无人值守时，一次 5xx 不该废掉整轮：pull/push 都过一遍重试
retry() { local n="$1"; shift; local i; for i in $(seq 1 "$n"); do "$@" && return 0; if [ "$i" -lt "$n" ]; then sleep $((i * 15)); fi; done; return 1; }

# 先显式 pull 基底，做两件事：
#   1) base 不存在时给出可读的失败原因，而不是让 podman 抛一句看不懂的 pull 错误
#   2) 拿到 digest 记进 label——只写 :latest 是浮动的，事后无法回答"这张桌面镜像是基于哪天的 base"
if ! retry 3 podman pull "$BASE" >/dev/null; then
  if [ -n "$BASE_TAG" ]; then
    # 指定了 tag 却拉不到：那个指针 tag 已被 prune 清掉，或者 base 那边隔太久才推上来。
    # 仍然退回 latest 而不是直接死——整晚一张镜像都不出，代价比"用了隔壁批次"更大。
    # 但不静默：base 没按指定批次拉到，就把本轮标成 unverified，最后不推 latest。
    echo "警告：$BASE 拉不下来，退回 latest；本轮标记为 base 未验证，不推 latest" >&2
    BASE_UNVERIFIED=1
    BASE_TAG=""
    BASE="$BASE_REPO:latest"
    retry 3 podman pull "$BASE" >/dev/null || { echo "base 镜像不可用：$BASE" >&2; exit 1; }
  else
    echo "base 镜像不可用：$BASE" >&2
    if [ "$V" = none ]; then
      echo "上游 fedora-bootc:45 拉不下来，检查 quay.io 可达性或稍后重试" >&2
    else
      echo "先手动跑一次 build-base（V=$V），再回来构建桌面镜像" >&2
    fi
    exit 1
  fi
fi
BASE_DIGEST="$(podman image inspect --format '{{.Digest}}' "$BASE" 2>/dev/null || true)"
# digest 拿不到时不拦构建（不要让一个纯元数据字段废掉整轮），只是少记一条 label
case "$BASE_DIGEST" in
  sha256:*)
    DIGEST_LABEL="--label org.opencontainers.image.base.digest=$BASE_DIGEST" ;;
  *)
    echo "警告：基底 digest 不是 sha256: 形态（$BASE_DIGEST），base.digest label 省略" >&2
    DIGEST_LABEL="" ;;
esac

# 第一步：照常构建一张普通镜像，先落在本地存储里，tag 带 raw 前缀，不推
# 基底刚在同一轮里 pull 过，这里不再 --pull：避免多一次联网，也保证 label 里的 digest 就是实际用的那份
podman build \
  --build-arg "BASE=$BASE" \
  --build-arg "ENVIRONMENT=$ENVGRP" \
  --label "org.opencontainers.image.source=https://github.com/$GITHUB_REPOSITORY" \
  --label "org.opencontainers.image.title=fedora-atomic-desktops-$NAME$SUFFIX" \
  --label "org.opencontainers.image.version=$TAG" \
  --label "org.opencontainers.image.revision=$GITHUB_SHA" \
  --label "org.opencontainers.image.created=$CREATED" \
  --label "org.opencontainers.image.base.name=$BASE" \
  $DIGEST_LABEL \
  -t "$IMG:raw-$TAG" \
  -f Containerfile .

# 第二步：chunkah 按文件内容重新切层。
# 镜像原来是几十层、最大一层 3.3 GB（桌面组那一层），任何改动都要整层重下；
# 切完之后同样的改动只会落到几个几十 MB 的层里。
# 配置从 podman inspect 读，labels（含 version/revision/containers.bootc）原样保留，
# 只有 created 会按 inspect 里的 Created 时间重算，所以不需要额外传 --source-date-epoch。
# --label KEY- 把从基底继承的 ostree/rpmostree 元数据全剥掉（否则镜像自称是 ostree 提交）；
# --annotation 只能加不能删，version 那条目录要用 tag 盖掉上游继承的 45.xxx 值。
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
  --max-layers 384 \
  --prune /sysroot/ \
  --label ostree.commit- \
  --label ostree.final-diffid- \
  --label ostree.bootable- \
  --label ostree.linux- \
  --label rpmostree.inputhash- \
  --annotation "org.opencontainers.image.version=$TAG" \
  --config /chunkah-config.json \
  --output oci:/run/out/chunked

# 切完立刻删掉未切的原始镜像：它和切好的产物同时存在时，磁盘峰值会多占一整份
podman rmi "$IMG:raw-$TAG" || true

# 第三步：把切好的镜像拉回本地存储，再把 tag 指过去（raw 那个不保留）
CHUNKED="$(podman pull "oci:$OUTDIR/chunked")"
if [ "$BASE_UNVERIFIED" = "1" ]; then
  podman tag "$CHUNKED" "$IMG:$TAG"
else
  podman tag "$CHUNKED" "$IMG:$TAG" "$IMG:latest"
fi
rm -rf "$OUTDIR" "$CFG"

# 先推不可变 tag，再推 latest：latest 永远指向一个已经完整发布出去的版本。
# base 没按指定批次拉到时不推 latest：latest 只允许指向批次一致的镜像，
# 否则一次静默回退就能让 latest 悄悄换到别的 base 上，事后无从查证。
retry 3 podman push "$IMG:$TAG"
if [ "$BASE_UNVERIFIED" = "1" ]; then
  echo "警告：base 未验证，跳过 latest 推送（本次只在 $IMG:$TAG 可拉）" >&2
else
  retry 3 podman push "$IMG:latest"
fi

podman images
