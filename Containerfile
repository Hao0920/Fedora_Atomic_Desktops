FROM quay.io/fedora/fedora-bootc:45

# 装哪套桌面由构建参数决定，五个镜像共用这一份
ARG ENVIRONMENT=@kde-desktop-environment

# 显卡变体：none / 580（GTX 1080 及更老）/ 620（GTX 16xx、RTX）
ARG DRIVER=none

# /usr/lib 下的覆盖文件（nouveau 屏蔽等）
COPY system_files/ /

# /opt 指向 /var/opt，否则开机后往 /opt 写东西会失败（/ 是只读的）
RUN rmdir /opt && ln -s -T /var/opt /opt

# 部分包的安装脚本需要这个目录存在
RUN mkdir -p /var/roothome

# dnf5 的 config-manager 等子命令在这个包里，基底没带
RUN dnf5 -y install dnf5-plugins && \
    dnf5 -y clean all

# rpmfusion：NVIDIA 和 ffmpeg 只在这里
RUN dnf5 -y install \
      https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-45.noarch.rpm \
      https://mirrors.rpmfusion.org/nonfree/fedora/rpmfusion-nonfree-release-45.noarch.rpm && \
    dnf5 -y clean all

# 显卡：rpmfusion 在 F45 只发源码（akmod），构建期现场编译
RUN set -eux; \
    trap 'rc=$?; [ "$rc" -eq 0 ] || { echo "== FAILED rc=$rc =="; rpm --eval "%{?_without_kmod_nvidia_detect}" || true; tail -n 200 /var/cache/akmods/*/*.log 2>/dev/null || true; }' EXIT; \
    case "$DRIVER" in \
      none) rm -f /usr/lib/modprobe.d/99-nvidia.conf; echo "no nvidia driver requested"; exit 0 ;; \
      580)  drvpkgs="akmod-nvidia-580xx xorg-x11-drv-nvidia-580xx xorg-x11-drv-nvidia-580xx-cuda" ;; \
      620)  drvpkgs="akmod-nvidia xorg-x11-drv-nvidia xorg-x11-drv-nvidia-cuda" ;; \
      *)    echo "unknown DRIVER: $DRIVER" >&2; exit 1 ;; \
    esac; \
    kver="$(rpm -q kernel --qf '%{VERSION}-%{RELEASE}.%{ARCH}\n' | sort -V | tail -1)"; \
    echo "kernel: $kver"; \
    dnf5 -y install akmods kmodtool "kernel-devel-$kver"; \
    getent passwd akmods >/dev/null || systemd-sysusers /usr/lib/sysusers.d/akmods.conf; \
    if [ "$DRIVER" = 580 ]; then \
        install -d /usr/lib/rpm/macros.d; \
        echo '%_without_kmod_nvidia_detect 1' > /usr/lib/rpm/macros.d/macros.nvidia-closed; \
        test "$(rpm --eval '%{?_without_kmod_nvidia_detect}')" = 1; \
    fi; \
    install -d /usr/lib/modules-load.d; \
    echo nvidia_drm > /usr/lib/modules-load.d/nvidia.conf; \
    echo nvidia_uvm >> /usr/lib/modules-load.d/nvidia.conf; \
    install -d -o akmods -g akmods /run/akmods; \
    dnf5 -y install $drvpkgs; \
    if ! akmods --force --kernels "$kver"; then \
        cat /var/cache/akmods/*/.last.log /var/cache/akmods/*/*.log 2>/dev/null | tail -200; \
        exit 1; \
    fi; \
    if [ "$DRIVER" = 580 ] && grep -rq "Using nvidia-open" /var/cache/akmods; then \
        echo "580 编成了 open 模块，Pascal 没有 GSP，装不上" >&2; \
        tail -40 /var/cache/akmods/*/*.log 2>/dev/null || true; \
        exit 1; \
    fi; \
    find "/usr/lib/modules/$kver/extra" -type f -name 'nvidia*.ko*' | sort; \
    test -n "$(find "/usr/lib/modules/$kver/extra" -type f -name 'nvidia*.ko*' -print -quit)"; \
    dnf5 -y remove akmods kmodtool kernel-devel-matched "kernel-devel-$kver" gcc make rpm-build; \
    rm -rf /run/akmods /var/cache/akmods /usr/lib/rpm/macros.d/macros.nvidia-closed; \
    dnf5 -y clean all

# 桌面环境，由 --build-arg ENVIRONMENT 指定
# 砍掉环境组自带的开发/办公之外的包袱：blender、切片软件、KDE 教育软件等
# 删包和装包必须在同一个 RUN，否则文件已经落在上一层，下载体积一分不省
RUN set -eux; \
    dnf5 -y install "$ENVIRONMENT"; \
    bloat="blender prusa-slicer meshlab slic3r openscad openscad-MCAD admesh printrun cura kstars klettres kalzium kgeography kiten parley step kig khangman ktouch kanagram kmplot kbruch kturtle cantor kwordquiz rocs blinken kalgebra marble"; \
    hit=""; \
    for p in $bloat; do rpm -q "$p" >/dev/null 2>&1 && hit="$hit $p"; done; \
    test -z "$hit" || dnf5 -y remove $hit; \
    if [ "$DRIVER" != none ]; then \
        rpm -q nvidia-gpu-firmware >/dev/null 2>&1 && dnf5 -y remove nvidia-gpu-firmware; \
        rm -f /usr/share/vulkan/icd.d/nouveau_icd.*.json; \
    fi; \
    dnf5 -y clean all

# 显示管理器都挂在 graphical.target 上，基底默认落在 multi-user
RUN systemctl set-default graphical.target

# 这个 timer 一有新镜像就自动应用并重启，不可变系统上不该由它决定时机
RUN systemctl mask bootc-fetch-apply-updates.timer

# 镜像里不能带固定 machine-id
RUN truncate -s 0 /etc/machine-id || rm -f /etc/machine-id

RUN bootc container lint
