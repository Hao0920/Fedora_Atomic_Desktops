#!/usr/bin/env bash
set -euo pipefail

# 清理 ghcr 上的旧 dated tag：每个包只保留最近 KEEP_VERSIONS 个版本，带 latest 的永远留着。
# 只删"全部 tag 都长成 CI 形态（日期-run 或 run-指针）"的版本，遇到别的 tag（latest、手工打的）一律跳过，
# 保证这个脚本不会误删人类手动推上去的东西。
# DRY_RUN=1 只打印清单不动手，第一次跑先用它看一遍。
KEEP="${KEEP_VERSIONS:-8}"
DRY="${DRY_RUN:-0}"
case "$KEEP" in
  ''|*[!0-9]*) echo "KEEP_VERSIONS 必须是正整数（当前 '${KEEP_VERSIONS:-}'）" >&2; exit 1 ;;
esac
[ "$KEEP" -ge 1 ] || { echo "KEEP_VERSIONS 必须 >= 1" >&2; exit 1; }
OWNER="$(echo "${GITHUB_REPOSITORY_OWNER:?}" | tr 'A-Z' 'a-z')"

AUTH="$(git config --get http.https://github.com/.extraheader || true)"
case "$AUTH" in
  *basic\ *) ;;
  *) echo "取不到 checkout 写入的凭据（http.https://github.com/.extraheader 为空），检查 persist-credentials" >&2; exit 1 ;;
esac
CRED="$(printf '%s' "${AUTH##*basic }" | base64 -d)"
TOKEN="${CRED#x-access-token:}"

PKGS=""
for d in kde gnome sway budgie cosmic; do
  for v in "" "-nvidia-580" "-nvidia-620"; do
    PKGS="$PKGS fedora-atomic-desktops-$d$v"
  done
done
PKGS="$PKGS fedora-atomic-desktops-nvidia-580-base fedora-atomic-desktops-nvidia-620-base"

OWNER="$OWNER" KEEP="$KEEP" DRY="$DRY" TOKEN="$TOKEN" PKGS="$PKGS" python3 - <<'PY'
import json, os, re, sys, urllib.error, urllib.request

owner = os.environ["OWNER"]
keep_n = int(os.environ["KEEP"])
dry = os.environ["DRY"] == "1"
token = os.environ["TOKEN"]
pkgs = os.environ["PKGS"].split()
API = os.environ.get("GITHUB_API_URL", "https://api.github.com").rstrip("/")
DATED = re.compile(r"\d{8}-\d+(?:-\d+)?|run-\d+(?:-\d+)?")

def call(method, path):
    req = urllib.request.Request(
        API + path, method=method,
        headers={
            "Authorization": "Bearer " + token,
            "Accept": "application/vnd.github+json",
            "X-GitHub-Api-Version": "2022-11-28",
        },
    )
    with urllib.request.urlopen(req, timeout=60) as r:
        body = r.read()
        return (json.loads(body) if body else None)

MAX_PAGES = 200  # 2 万个版本，正常仓库到不了；真到了说明有异常，不能当"清理完成"

class PageCap(RuntimeError):
    pass

def list_versions(pkg):
    # 必须翻页：一个包长期跑 nightly 很容易过 100 个版本，只读第一页会漏掉最老的那批。
    # 一直读到不满一页为止；只有撞上 MAX_PAGES 才停，并且报错而不是假装读完了。
    out, page = [], 1
    while True:
        vs = call("GET", f"/users/{owner}/packages/container/{pkg}/versions?per_page=100&page={page}") or []
        if not vs:
            return out
        out.extend(vs)
        if len(vs) < 100:
            return out
        page += 1
        if page > MAX_PAGES:
            raise PageCap(f"读到第 {MAX_PAGES} 页仍有满页返回，分页没有读完")

errors = 0
for pkg in pkgs:
    try:
        versions = list_versions(pkg)
    except PageCap as e:
        errors += 1
        print(f"失败 {pkg}: {e}（结果不完整，不能当作清理完成）")
        continue
    except urllib.error.URLError as e:
        if getattr(e, "code", None) == 404:
            print(f"跳过 {pkg}: 包不存在")
        else:
            errors += 1
            print(f"失败 {pkg}: 列版本 {e}")
        continue
    versions.sort(key=lambda v: v["created_at"], reverse=True)
    keep = {v["id"] for v in versions[:keep_n]}
    for v in versions:
        tags = ((v.get("metadata") or {}).get("container") or {}).get("tags") or []
        if "latest" in tags:
            keep.add(v["id"])
    deleted = 0
    for v in versions:
        tags = ((v.get("metadata") or {}).get("container") or {}).get("tags") or []
        if v["id"] in keep:
            continue
        if not tags or not all(DATED.fullmatch(t) for t in tags):
            print(f"  保留 {pkg} id={v['id']} tags={tags}（非纯日期 tag，不自动删）")
            continue
        if dry:
            print(f"  [dry-run] 将删除 {pkg} {tags}")
            deleted += 1
            continue
        try:
            call("DELETE", f"/users/{owner}/packages/container/{pkg}/versions/{v['id']}")
            deleted += 1
            print(f"  删除 {pkg} {tags}")
        except urllib.error.URLError as e:
            errors += 1
            print(f"  删除失败 {pkg} {tags}: {e}")
    print(f"{pkg}: 共 {len(versions)} 个版本，{'拟删除' if dry else '删除'} {deleted}，保留 {len(versions) - deleted}")

if errors:
    print(f"有 {errors} 处失败")
    sys.exit(1)
print("全部完成")
PY
