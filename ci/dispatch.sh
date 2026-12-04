#!/usr/bin/env bash
set -euo pipefail

# 参数：要构建的驱动变体（none / 580 / 620）。
# base workflow 里三个触发 job 各调一次，这样一个 base 编译失败只影响它自己那 5 个变体，
# 不会连累不带驱动的那 5 个（它们跟 nvidia base 本来就无关）。
VARIANT="${1:?用法: dispatch.sh none|580|620}"

case "$VARIANT" in
  none|580|620) ;;
  *) echo "unknown variant: $VARIANT" >&2; exit 1 ;;
esac

AUTH="$(git config --get http.https://github.com/.extraheader || true)"
# checkout 把 token 写在自己的配置（v6 起放进 RUNNER_TEMP 的凭据文件再用 include.path 引用，v7 沿用），
# 键名不变、git config 读配置时会跟随 include，所以这条路仍然有效；取不到就直接报死
case "$AUTH" in
  *basic\ *) ;;
  *) echo "取不到 checkout 写入的凭据（http.https://github.com/.extraheader 为空），检查 persist-credentials" >&2; exit 1 ;;
esac
CRED="$(printf '%s' "${AUTH##*basic }" | base64 -d)"
TOKEN="${CRED#x-access-token:}"

# 传给桌面构建的是 base 推的指针 tag run-<RUN_ID>-<ATTEMPT>（见 ci/build-base.sh）。
# 这里不再自己算日期：日期+run号 的 tag 取决于执行时的本地时间，跨过午夜时
# base job 和这个 dispatch job 会算出不同的日期，桌面就拿不到本批的 base。
# RUN_ID 在同一个 workflow run 的所有 job 里都一样，与时间无关；
# 重跑时 RUN_ID 不变、ATTEMPT 递增，所以 attempt 也要进 tag，两次重跑各有各的指针。
# none 变体不经过 nvidia base，不带这个参数。
BASE_TAG=""
if [ "$VARIANT" != none ]; then
  BASE_TAG="run-${GITHUB_RUN_ID:?}-${GITHUB_RUN_ATTEMPT:-1}"
fi

ARGS=(-f "variant=$VARIANT")
[ -z "$BASE_TAG" ] || ARGS+=(-f "base_tag=$BASE_TAG")

for w in kde gnome sway budgie cosmic; do
  # 网络抖动时重试，触发失败会让当天的桌面镜像停在旧版本
  for i in 1 2 3; do
    if GH_TOKEN="$TOKEN" gh workflow run "build-$w.yml" --ref main "${ARGS[@]}"; then
      echo "dispatched build-$w.yml (variant=$VARIANT)"
      break
    fi
    if [ "$i" = 3 ]; then
      echo "gave up on build-$w.yml (variant=$VARIANT)" >&2
      exit 1
    fi
    sleep 10
  done
done
