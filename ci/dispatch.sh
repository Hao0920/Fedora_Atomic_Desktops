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

# base 的不可变 tag 和 build-base.sh 用同一个公式：日期（Asia/Shanghai）+ run number，重跑补 attempt。
# 带着它触发，桌面构建就不用猜 latest 是哪一批——同一轮派出去的 5 个桌面用的是同一份 base。
# none 变体不经过 nvidia base，不带这个参数。
BASE_TAG=""
if [ "$VARIANT" != none ]; then
  BASE_TAG="$(TZ=Asia/Shanghai date +%Y%m%d)-$GITHUB_RUN_NUMBER"
  [ "${GITHUB_RUN_ATTEMPT:-1}" = "1" ] || BASE_TAG="$BASE_TAG-$GITHUB_RUN_ATTEMPT"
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
