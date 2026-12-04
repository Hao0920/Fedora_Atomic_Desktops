#!/usr/bin/env bash
# 仓库自检：在烧掉一次 90 分钟构建之前，先把语法类错误挡在本地/CI 入口
set -uo pipefail
cd "$(dirname "$0")/.."

rc=0
ok()   { printf 'OK    %s\n' "$*"; }
fail() { printf 'FAIL  %s\n' "$*"; rc=1; }
skip() { printf 'SKIP  %s\n' "$*"; }

# 1) workflow 里不允许出现表达式：网页粘贴链路会把 ${{ }} 改写成短链，历史上因此两次 Invalid workflow file
if grep -rn '\${{' .github/ >/dev/null 2>&1; then
  fail "workflow 里出现 \${{ }} 表达式"
  grep -rn '\${{' .github/
else
  ok "无 \${{ }} 表达式"
fi

# 2) YAML 可解析
if python3 -c 'import yaml' >/dev/null 2>&1; then
  python3 - <<'PY' || rc=1
import glob, sys, yaml
bad = 0
files = sorted(glob.glob(".github/workflows/*.yml") + glob.glob(".github/workflows/*.yaml") + [".github/dependabot.yml"])
for f in files:
    try:
        yaml.safe_load(open(f))
    except Exception as e:
        print("FAIL  %s: %s" % (f, e)); bad = 1
if not bad:
    print("OK    YAML 解析（%d 个文件）" % len(files))
sys.exit(bad)
PY
else
  skip "YAML 解析（没有 PyYAML，跳过）"
fi

# 3) Containerfile 每个 RUN 块单独过 bash -n
python3 - <<'PY' || rc=1
import os, subprocess, sys, tempfile
lines = open("Containerfile").read().split("\n")
blocks, i = [], 0
while i < len(lines):
    if lines[i].startswith("RUN "):
        buf = lines[i][4:]
        while buf.rstrip().endswith("\\") and i + 1 < len(lines):
            i += 1
            buf = buf.rstrip()[:-1] + "\n" + lines[i]
        blocks.append(buf)
    i += 1
bad = 0
for n, b in enumerate(blocks, 1):
    fd, path = tempfile.mkstemp(suffix=".sh"); os.close(fd)
    with open(path, "w") as fh:
        fh.write("#!/bin/bash\nset -euo pipefail\n" + b + "\n")
    r = subprocess.run(["bash", "-n", path], capture_output=True, text=True)
    os.unlink(path)
    if r.returncode:
        print("FAIL  Containerfile RUN #%d: %s" % (n, r.stderr.strip())); bad = 1
if not bad:
    print("OK    Containerfile %d 个 RUN 块" % len(blocks))

# 续行符写漏时，后续行会变成孤立行，Containerfile 解析时报未知指令，这里提前拦住
INSTR = {"FROM", "RUN", "ARG", "COPY", "ADD", "ENV", "LABEL", "WORKDIR", "USER",
         "EXPOSE", "ENTRYPOINT", "CMD", "VOLUME", "SHELL", "HEALTHCHECK",
         "STOPSIGNAL", "ONBUILD", "MAINTAINER"}
cont, orphans = False, []
for idx, line in enumerate(lines, 1):
    if cont:
        cont = line.rstrip().endswith("\\")
        continue
    s = line.strip()
    if not s or s.startswith("#"):
        continue
    if s.split(None, 1)[0].upper() not in INSTR:
        orphans.append((idx, s[:70]))
    cont = line.rstrip().endswith("\\")
if orphans:
    for idx, s in orphans:
        print("FAIL  Containerfile 第 %d 行是孤立行（大概率漏了续行符 \\）：%s" % (idx, s))
    bad = 1
else:
    print("OK    Containerfile 无孤立行")
sys.exit(bad)
PY

# 4) Containerfile 的收尾必须是 lint
if tail -n 3 Containerfile | grep -q 'bootc container lint'; then
  ok "Containerfile 以 bootc container lint 收尾"
else
  fail "Containerfile 最后一句不是 bootc container lint"
fi

# 5) 脚本语法
for s in ci/*.sh; do
  if bash -n "$s" 2>/dev/null; then ok "bash -n $s"; else fail "bash -n $s"; fi
done

# 6) 每份 workflow 的 D 与文件名对得上，且三个变体齐全
for f in .github/workflows/build-*.yml; do
  want="$(basename "$f" .yml)"; want="${want#build-}"
  got="$(grep -m1 '^ *D:' "$f" | awk '{print tolower($2)}')"
  [ "$want" = "$got" ] || fail "$f 的 D=$got 与文件名 $want 不一致"
  for v in none 580 620; do
    grep -q "^      V: $v$" "$f" || fail "$f 缺 V: $v 的 job"
  done
done
[ "$rc" -eq 0 ] && ok "五份 workflow 的 D 与三个变体齐全"

exit "$rc"
