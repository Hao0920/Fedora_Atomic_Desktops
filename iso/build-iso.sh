#!/usr/bin/env bash
# 本机产 ISO：桌面镜像 → ISO 构建镜像 → image-builder 出 bootc-generic-iso
# 用法：
#   ./iso/build-iso.sh                              # 默认 latest
#   ./iso/build-iso.sh <镜像:tag> [输出目录]
#
# 全程在本机跑，产物不经过网络，适合你这种下载带宽被卡死的情况。
set -euo pipefail

IMG="${1:-ghcr.io/hao0920/fedora-atomic-desktops-kde-nvidia-580:latest}"
OUT="${2:-$PWD/out-iso}"
HERE="$(cd "$(dirname "$0")" && pwd)"
BIB_IMG="ghcr.io/osbuild/image-builder:latest"

mkdir -p "$OUT"

echo "==> 1/4 拉取桌面镜像 $IMG"
sudo podman pull "$IMG"

echo "==> 2/4 构建 ISO 构建镜像（叠 anaconda）"
sudo podman build \
  --build-arg "BASE=$IMG" \
  --build-arg "PAYLOAD=$IMG" \
  -t localhost/bootc-iso-builder \
  -f "$HERE/Containerfile.iso" "$HERE"

echo "==> 3/4 拉取 image-builder（官方 CLI 容器）"
sudo podman pull "$BIB_IMG"

# image-builder 的类型名在文档里有 generic-iso 和 bootc-generic-iso 两种写法，
# 先试短名，不行再试长名，避免白跑一遍几十分钟。
run_bib() {
  sudo podman run --rm --privileged \
    --security-opt label=type:unconfined_t \
    -v /var/lib/containers/storage:/var/lib/containers/storage \
    -v "$OUT":/output \
    "$BIB_IMG" \
    build \
      --bootc-ref localhost/bootc-iso-builder \
      --bootc-installer-payload-ref "$IMG" \
      --bootc-default-fs ext4 \
      "$1"
}

echo "==> 4/4 生成 ISO（generic-iso，内嵌 payload，离线安装）"
if ! run_bib generic-iso; then
  echo "!! generic-iso 不被这个 image-builder 版本接受，改用 bootc-generic-iso 重试"
  run_bib bootc-generic-iso
fi

ls -lh "$OUT"
cat <<'EOM'

完成。下一步：

1) 校验产物
   sudo dnf install -y isomd5sum && checkisomd5 out-iso/*.iso

2) 写 U 盘（把 /dev/sdX 换成你的 U 盘，别写错盘）
   sudo dd if=out-iso/*.iso of=/dev/sdX bs=16M oflag=direct status=progress conv=fsync

3) 装机前注意
   - anaconda 的 bootc 指令里没有 clearpart，"目标磁盘"由安装界面自己选；
     想全自动整盘装，需要另写一份完整 kickstart 并用 inst.ks= 指过去。
   - Secure Boot 开着的话，装完 nvidia akmods 没有 MOK 登记，会退回 nouveau
     （能亮、没加速）。要么装前在 BIOS 关掉，要么装完 mokutil --import 登记后重启。
EOM
