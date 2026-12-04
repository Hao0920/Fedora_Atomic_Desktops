#!/usr/bin/env bash
set -euo pipefail

# 驱动变体：580 = Maxwell/Pascal/Volta（无 GSP，闭源模块），620 = Turing 及更新（GSP，开源模块）
case "${V:?V is not set}" in
  580) DRIVER=580 ;;
  620) DRIVER=620 ;;
  *) echo "unknown driver variant: $V" >&2; exit 1 ;;
esac

OWNER="$(echo "${GITHUB_REPOSITORY%%/*}" | tr 'A-Z' 'a-z')"
IMG="ghcr.io/$OWNER/fedora-atomic-desktops-nvidia-$V-base"
BASE="quay.io/fedora/fedora-bootc:45"

# chunkah：按 digest 固定，避免上游 latest 漂移把构建结果带偏
CHUNKAH="quay.io/coreos/chunkah@sha256:71e593421c5de7dcc7c8c5c50e98d3bac572055a76f399f61a491d123c20a523"

# 不可变 tag：日期 + run number；同一 run 重跑时补 attempt，避免覆盖已推出去的同名 tag
TAG="$(TZ=Asia/Shanghai date +%Y%m%d)-${GITHUB_RUN_NUMBER:?}"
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

# 显式 pull 基底并取 digest：label 里要记的是这一个具体基底，不是一个浮动 tag
if ! retry 3 podman pull "$BASE" >/dev/null; then
  echo "上游基底不可用：$BASE" >&2
  exit 1
fi
BASE_DIGEST="$(podman image inspect --format '{{.Digest}}' "$BASE" 2>/dev/null || true)"
case "$BASE_DIGEST" in
  sha256:*)
    DIGEST_LABEL="--label org.opencontainers.image.base.digest=$BASE_DIGEST" ;;
  *)
    echo "警告：基底 digest 不是 sha256: 形态（$BASE_DIGEST），base.digest label 省略" >&2
    DIGEST_LABEL="" ;;
esac

podman build \
  --build-arg "BASE=$BASE" \
  --build-arg "DRIVER=$DRIVER" \
  --label "org.opencontainers.image.source=https://github.com/$GITHUB_REPOSITORY" \
  --label "org.opencontainers.image.title=fedora-atomic-desktops-nvidia-$V-base" \
  --label "org.opencontainers.image.version=$TAG" \
  --label "org.opencontainers.image.revision=$GITHUB_SHA" \
  --label "org.opencontainers.image.created=$CREATED" \
  --label "org.opencontainers.image.base.name=$BASE" \
  $DIGEST_LABEL \
  -t "$IMG:raw-$TAG" \
  -f Containerfile.nvidia .

# base 只有 ~1.8 GB，160 层足够；桌面镜像给 384，因为 KDE 一个组就带几百个包
# 上限放宽是为了少合并小层：合并得越狠，改一处就要整块重下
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
  --max-layers 160 \
  --prune /sysroot/ \
  --label ostree.commit- \
  --label ostree.final-diffid- \
  --label ostree.bootable- \
  --label ostree.linux- \
  --label rpmostree.inputhash- \
  --annotation "org.opencontainers.image.version=$TAG" \
  --config /chunkah-config.json \
  --output oci:/run/out/chunked

podman rmi "$IMG:raw-$TAG" || true

CHUNKED="$(podman pull "oci:$OUTDIR/chunked")"
podman tag "$CHUNKED" "$IMG:$TAG" "$IMG:latest"
rm -rf "$OUTDIR" "$CFG"

# 先推不可变 tag，再推 latest：latest 永远指向一个已经完整发布出去的版本
retry 3 podman push "$IMG:$TAG"
retry 3 podman push "$IMG:latest"

# 再推一个只给 CI 内部用的指针 tag：run-<RUN_ID>-<ATTEMPT>。
# 派生桌面构建时要告诉它"用我这一批 base"，而日期+run号 的 tag 是拿构建机器本地时间算的，
# 跨过午夜那两个 job 算出来的日期会不一样。RUN_ID 在整个 workflow run 里恒定，不受时间影响；
# 但重跑（Re-run）时 RUN_ID 不变、只有 RUN_ATTEMPT 递增，所以 attempt 必须进 tag——
# 否则第二次重跑会覆盖第一次的指针，把还在拉 base 的桌面悄悄指到另一张镜像上。
POINTER="run-$GITHUB_RUN_ID-${GITHUB_RUN_ATTEMPT:-1}"
podman tag "$IMG:$TAG" "$IMG:$POINTER"
retry 3 podman push "$IMG:$POINTER"

podman images
