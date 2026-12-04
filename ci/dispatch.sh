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

AUTH="$(git config --get http.https://github.com/.extraheader)"
CRED="$(printf '%s' "${AUTH##*basic }" | base64 -d)"
TOKEN="${CRED#x-access-token:}"

for w in kde gnome sway budgie cosmic; do
  # 网络抖动时重试，触发失败会让当天的桌面镜像停在旧版本
  for i in 1 2 3; do
    if GH_TOKEN="$TOKEN" gh workflow run "build-$w.yml" --ref main -f "variant=$VARIANT"; then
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
