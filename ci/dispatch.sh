#!/usr/bin/env bash
set -euo pipefail

# base 构建完成后触发五个桌面 workflow。用 GITHUB_TOKEN 的 actions:write 权限，
# 这条通路不需要在 YAML 里写表达式：token 从 checkout 留下的 git 配置里取
AUTH="$(git config --get http.https://github.com/.extraheader)"
CRED="$(printf '%s' "${AUTH##*basic }" | base64 -d)"
TOKEN="${CRED#x-access-token:}"

for w in kde gnome sway budgie cosmic; do
  # 网络抖动时重试，触发失败会让当天的桌面镜像停在旧版本
  for i in 1 2 3; do
    if GH_TOKEN="$TOKEN" gh workflow run "build-$w.yml" --ref main; then
      echo "dispatched build-$w.yml"
      break
    fi
    if [ "$i" = 3 ]; then
      echo "gave up on build-$w.yml" >&2
      exit 1
    fi
    sleep 10
  done
done
