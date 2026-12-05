#!/usr/bin/env bash
# 仓库自检：在烧掉一次构建之前，先把语法和跨文件一致性错误挡在 CI 入口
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

# 3) 每份 Containerfile 的 RUN 块单独过 bash -n，并检查有没有漏写续行符导致的孤立行
python3 - <<'PY' || rc=1
import glob, os, subprocess, sys, tempfile

INSTR = {"FROM", "RUN", "ARG", "COPY", "ADD", "ENV", "LABEL", "WORKDIR", "USER",
         "EXPOSE", "ENTRYPOINT", "CMD", "VOLUME", "SHELL", "HEALTHCHECK",
         "STOPSIGNAL", "ONBUILD", "MAINTAINER"}

bad = 0
for cf in sorted(glob.glob("Containerfile*")):
    lines = open(cf).read().split("\n")

    blocks, i = [], 0
    while i < len(lines):
        if lines[i].startswith("RUN "):
            buf = lines[i][4:]
            while buf.rstrip().endswith("\\") and i + 1 < len(lines):
                i += 1
                buf = buf.rstrip()[:-1] + "\n" + lines[i]
            blocks.append(buf)
        i += 1

    for n, b in enumerate(blocks, 1):
        fd, path = tempfile.mkstemp(suffix=".sh"); os.close(fd)
        with open(path, "w") as fh:
            fh.write("#!/bin/bash\nset -euo pipefail\n" + b + "\n")
        r = subprocess.run(["bash", "-n", path], capture_output=True, text=True)
        os.unlink(path)
        if r.returncode:
            print("FAIL  %s RUN #%d: %s" % (cf, n, r.stderr.strip())); bad = 1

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
    for idx, s in orphans:
        print("FAIL  %s 第 %d 行是孤立行（大概率漏了续行符 \\）：%s" % (cf, idx, s)); bad = 1

    if not bad:
        print("OK    %s：%d 个 RUN 块，无孤立行" % (cf, len(blocks)))
sys.exit(bad)
PY

# 4) 每份 Containerfile 的收尾必须是 lint
for cf in Containerfile*; do
  if tail -n 3 "$cf" | grep -q 'bootc container lint'; then
    ok "$cf 以 bootc container lint 收尾"
    # 严格模式 + 三条豁免必须同时在场：单独 --fatal-warnings 会让已知三条挡住构建，
    # 单独 --skip 没有门槛；少了 --fatal-warnings 就等于把未知警告的门槛悄悄关掉了
    if tail -n 3 "$cf" | grep -q -- '--fatal-warnings --skip sysusers --skip var-tmpfiles --skip nonempty-run-tmp'; then
      ok "$cf 的 lint 为严格模式（豁免已知三条）"
    else
      fail "$cf 的 lint 没开严格模式或豁免列表不全"
    fi
  else
    fail "$cf 最后一句不是 bootc container lint"
  fi
done

# 5) 脚本语法
for s in ci/*.sh; do
  if bash -n "$s" 2>/dev/null; then ok "bash -n $s"; else fail "bash -n $s"; fi
done

# 6) base 批次绑定：build.sh 从事件 JSON 读 base_tag，dispatch.sh 要把它传下去
grep -q 'GITHUB_EVENT_PATH' ci/build.sh      || fail "ci/build.sh 没有从事件 JSON 读 base_tag"
grep -q 'base_tag=\$BASE_TAG' ci/dispatch.sh || fail "ci/dispatch.sh 没有把 base_tag 传给桌面 workflow"

# 6a) tag 不许两边各自按本地日期算：跨午夜 base 与 dispatch 会算出不同日期。
#     统一用 run-<RUN_ID>-<ATTEMPT> 指针：RUN_ID 在同一 workflow run 的所有 job 里恒定，
#     不依赖本地日期（跨午夜不会错），-<ATTEMPT> 让每次重跑各有各的指针（不覆盖上一轮）。
# 指针 tag 必须是 run-<RUN_ID>-<ATTEMPT>：重跑时 RUN_ID 不变、ATTEMPT 递增，
# 少了 ATTEMPT 第二次重跑就会覆盖第一轮的指针，把还没拉 base 的桌面指到别的镜像上。
grep -q 'run-\$GITHUB_RUN_ID-\${GITHUB_RUN_ATTEMPT'     ci/build-base.sh || fail "ci/build-base.sh 的指针 tag 没带 GITHUB_RUN_ATTEMPT（重跑会覆盖上一轮）"
grep -q 'run-\${GITHUB_RUN_ID:?}-\${GITHUB_RUN_ATTEMPT' ci/dispatch.sh  || fail "ci/dispatch.sh 生成的 base_tag 没带 GITHUB_RUN_ATTEMPT"
grep -q 'run-\[0-9\]+-\[0-9\]+'                        ci/build.sh     || fail "ci/build.sh 的 tag 形态校验没接受 run-<数字>-<数字>"
grep -q 'run-\\d+(?:-\\d+)?'                        ci/prune.sh     || fail "ci/prune.sh 的清理规则不认 run-指针（tag 会堆积）"
# 清理要宽、消费要严：prune 连旧格式 run-<RUN_ID> 一起收（历史残留能被收掉），
# build.sh 只认新的 run-<RUN_ID>-<ATTEMPT>（旧格式拉进来就会串批次）。
# 回退必须留痕：拉不到指定 base 时不许静默推 latest
grep -q 'BASE_UNVERIFIED' ci/build.sh || fail "ci/build.sh 回退 latest 后没有标记，会和正常批次混在一起"

# 6b) build.sh 引用的 base 镜像名，必须与 build-base.sh 产出的命名规则一致
grep -q 'nvidia-$V-base' ci/build-base.sh || fail "ci/build-base.sh 的产物名不含 nvidia-\$V-base 规则"
for v in 580 620; do
  grep -q "nvidia-$v-base" ci/build.sh || fail "ci/build.sh 没有引用 nvidia-$v-base"
done
[ "$rc" -eq 0 ] && ok "base 镜像命名规则在 build-base.sh 与 build.sh 之间一致"

# 7) 桌面 workflow：文件名对得上 D，三个变体齐全；base workflow：只有 580/620
for f in .github/workflows/build-*.yml; do
  base="$(basename "$f" .yml)"; base="${base#build-}"
  if [ "$base" = "base" ]; then
    for v in 580 620; do
      grep -q "^      V: $v$" "$f" || fail "$f 缺 V: $v 的 job"
    done
    grep -q '^      V: none$' "$f" && fail "$f 不应有 none 变体（none 直接用上游基底）"
    # 定时是可选开关：声明了 schedule 就必须配 cron（注释里的示例不算）
    if grep -q '^  schedule:' "$f"; then
      grep -q '^    - cron:' "$f" || fail "$f 声明了 schedule 但缺 cron"
    fi
    grep -q '^  actions: write' "$f"     || fail "$f 缺 actions: write（无法触发桌面 workflow）"
    # 每个变体各有一个触发 job，且只依赖自己那个 base：一个 base 失败不该拖垮其他变体
    for v in 580 620; do
      grep -q "^    needs: \[nvidia-$v\]$" "$f" || fail "$f 缺 needs: [nvidia-$v] 的触发 job"
      grep -q "bash ci/dispatch.sh $v$"    "$f" || fail "$f 缺 dispatch.sh $v 的触发步骤"
    done
    grep -q 'bash ci/dispatch.sh none'     "$f" || fail "$f 缺 dispatch.sh none 的触发步骤"
    grep -q '^    needs: \[nvidia-580, nvidia-620\]$' "$f" && \
      fail "$f 还有依赖两个 base 的触发 job（一个失败会连带跳过不带驱动的变体）"
    grep -q '^concurrency:' "$f" || fail "$f 缺 concurrency（nightly 重复触发会叠加）"
    [ -f ci/dispatch.sh ] || fail "ci/dispatch.sh 缺失"
    [ -f ci/prune.sh ] || fail "ci/prune.sh 缺失（ghcr 旧 tag 无人清理）"
  else
    got="$(grep -m1 '^ *D:' "$f" | awk '{print tolower($2)}')"
    [ "$base" = "$got" ] || fail "$f 的 D=$got 与文件名 $base 不一致"
    for v in none 580 620; do
      grep -q "^      V: $v$" "$f" || fail "$f 缺 V: $v 的 job"
      grep -q "if: inputs.variant == 'all' || inputs.variant == '$v'" "$f" || fail "$f 的 V: $v job 没有按 variant 输入做判断"
    done
    grep -q '^      variant:' "$f"           || fail "$f 缺 workflow_dispatch 的 variant 输入"
    grep -q '^      base_tag:' "$f"          || fail "$f 缺 base_tag 输入（base 批次绑定要用）"
    grep -q 'bash ci/dispatch.sh' "$f"       && fail "$f 不该自己 dispatch"
    grep -q '^concurrency:' "$f" && fail "$f 顶层不要声明 concurrency（三个变体分派会互相顶掉）"
    for v in none 580 620; do
      grep -q "^      group: build-$base-$v\$" "$f" || fail "$f 的 V: $v job 缺 job 级并发组（同变体并发会互相覆盖 latest）"
    done
  fi
done

exit "$rc"
