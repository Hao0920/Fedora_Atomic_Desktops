#!/usr/bin/env bash
set -euo pipefail

# 清理 ghcr 上的旧 dated tag：每个包只保留最近 KEEP_VERSIONS 个版本，带 latest 的永远留着。
# 只删"全部 tag 都长成日期-run 形态"的版本，遇到别的 tag（latest、手工打的）一律跳过，
# 保证这个脚本不会误删人类手动推上去的东西。
KEEP="${KEEP_VERSIONS:-8}"
OWNER="$(echo "${GITHUB_REPOSITORY_OWNER:?}" | tr 'A-Z' 'a-z')"

AUTH="$(git config --get http.https://github.com/.extraheader)"
CRED="$(printf '%s' "${AUTH##*basic }" | base64 -d)"
TOKEN="${CRED#x-access-token:}"

PKGS=""
for d in kde gnome sway budgie cosmic; do
  for v in "" "-nvidia-580" "-nvidia-620"; do
    PKGS="$PKGS fedora-atomic-desktops-$d$v"
  done
done
PKGS="$PKGS fedora-atomic-desktops-nvidia-580-base fedora-atomic-desktops-nvidia-620-base"

OWNER="$OWNER" KEEP="$KEEP" TOKEN="$TOKEN" PKGS="$PKGS" python3 - <<'PY'
import json, os, re, sys, urllib.error, urllib.request

owner = os.environ["OWNER"]
keep_n = int(os.environ["KEEP"])
token = os.environ["TOKEN"]
pkgs = os.environ["PKGS"].split()
API = os.environ.get("GITHUB_API_URL", "https://api.github.com")
DATED = re.compile(r"\d{8}-\d+(?:-\d+)?")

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

errors = 0
for pkg in pkgs:
    try:
        versions = call("GET", f"/users/{owner}/packages/container/{pkg}/versions?per_page=100") or []
    except urllib.error.HTTPError as e:
        print(f"跳过 {pkg}: HTTP {e.code}")
        continue
    versions.sort(key=lambda v: v["created_at"], reverse=True)
    keep = {v["id"] for v in versions[:keep_n]}
    for v in versions:
        tags = ((v.get("metadata") or {}).get("container") or {}).get("tags") or []
        if "latest" in tags:
            keep.add(v["id"])
    deleted = 0
    for v in versions:
        if v["id"] in keep:
            continue
        tags = ((v.get("metadata") or {}).get("container") or {}).get("tags") or []
        if not tags or not all(DATED.fullmatch(t) for t in tags):
            print(f"  跳过 {pkg} id={v['id']} tags={tags}")
            continue
        try:
            call("DELETE", f"/users/{owner}/packages/container/{pkg}/versions/{v['id']}")
            deleted += 1
            print(f"  删除 {pkg} {tags}")
        except urllib.error.HTTPError as e:
            errors += 1
            print(f"  删除失败 {pkg} {tags}: HTTP {e.code} {e.reason}")
    print(f"{pkg}: 共 {len(versions)} 个版本，保留 {len(versions) - deleted}，删除 {deleted}")

print(f"失败 {errors} 个" if errors else "全部完成")
PY
