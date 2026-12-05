# 桌面镜像：在 base 镜像之上只装 comps 环境组。
# BASE 可以是上游 fedora-bootc（不带驱动），也可以是 Containerfile.nvidia 产出的驱动 base 镜像
ARG BASE=quay.io/fedora/fedora-bootc:45

FROM ${BASE}

# 装哪套桌面由构建参数决定，五个镜像共用这一份
ARG ENVIRONMENT=@kde-desktop-environment
# FROM 之前的 ARG 只在 FROM 里有效，RUN 里要用得在 stage 内再声明一次
ARG BASE

# /usr/lib 下的覆盖文件（nouveau 屏蔽）。驱动 base 里已有，这里再拷一次是给不带驱动的镜像用
COPY system_files/ /

# 以下准备步骤在驱动 base 里已经做过，写成幂等形式，让两种 BASE 都适用
RUN if [ ! -L /opt ]; then rmdir /opt; fi && ln -sfnT /var/opt /opt && test -L /opt

RUN mkdir -p /var/roothome

RUN rpm -q dnf5-plugins >/dev/null 2>&1 || \
    { dnf5 -y install dnf5-plugins && dnf5 -y clean all; }

RUN rpm -q rpmfusion-free-release >/dev/null 2>&1 || \
    { dnf5 -y install \
        https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-45.noarch.rpm \
        https://mirrors.rpmfusion.org/nonfree/fedora/rpmfusion-nonfree-release-45.noarch.rpm && \
      dnf5 -y clean all; }

# 没有 NVIDIA 驱动的镜像（核显 / AMD / Intel）不该屏蔽 nouveau
RUN if ! compgen -G "/usr/lib/modules/*/extra/nvidia*" >/dev/null; then \
        rm -f /usr/lib/modprobe.d/99-nvidia.conf; \
    fi

# 桌面环境，由 --build-arg ENVIRONMENT 指定
# F45 的五个环境组都不带 blender/切片软件/KDE 教育软件，不需要额外清理
# 小游戏是从 kde-apps 组带进来的（kmahjongg 麻将 / kmines 扫雷 / kpat 纸牌），删掉。
# plasma-discover-packagekit 是 Discover 的 rpm 后端。PackageKit 的 unit 自带
# ConditionPathExists=!/run/ostree-booted，而 bootc 就是 ostree 后端，这个文件一直在，
# 所以服务永远被跳过、D-Bus 激活永远失败，Discover 一探测就弹一次 "unit failed"。
# 这套系统里 rpm 归镜像管，Discover 只该是 Flatpak 商店，留着这个后端没有任何正面作用。
# 都是顶层应用/插件，没有别的包依赖它们；--no-autoremove 保证不会顺手动到共享库。
# PackageKit 本体不动：gnome-software 硬依赖它，而五个桌面共用这一份 Containerfile。
RUN set -eux; \
    dnf5 -y install "$ENVIRONMENT"; \
    gone=""; \
    for p in kmahjongg kmines kpat plasma-discover-packagekit; do rpm -q "$p" >/dev/null 2>&1 && gone="$gone $p"; done; \
    if [ -n "$gone" ]; then dnf5 -y remove --no-autoremove $gone; fi; \
    rpm -q fedora-workstation-repositories >/dev/null 2>&1 && \
        dnf5 -y remove --no-autoremove fedora-workstation-repositories || true; \
    dnf5 -y clean all

# 商店由 comps 组自带：KDE/Budgie 是 Discover，GNOME 是 GNOME Software，COSMIC 是 COSMIC Store。
# 只有 Sway 组里既没有商店也没有 flatpak 命令（swaywm 只有 14 个包），补 CLI 并预置 Bazaar。
# Bazaar 是 Flathub 客户端，本身就是 Flatpak 应用，所以走 preinstall 而不是 rpm。
RUN set -eux; \
    if [ "$ENVIRONMENT" = "@sway-desktop-environment" ]; then \
        dnf5 -y install flatpak; \
        mkdir -p /usr/share/flatpak/preinstall.d; \
        printf '%s\n' \
            '[Flatpak Preinstall io.github.kolunmi.Bazaar]' \
            'Branch=stable' \
            > /usr/share/flatpak/preinstall.d/bazaar.preinstall; \
        dnf5 -y clean all; \
    fi

# 只留 Flathub。写在 /usr 下属于镜像层，本地改不掉，随镜像更新。
# Fedora Flatpaks 源（registry.fedoraproject.org）包少、更新慢，且与 Flathub 同名冲突。
# 取文件用 python3 而不是 curl：base 不保证有 curl，跟下面 rime 那段保持同一种取法。
RUN set -eux; \
    mkdir -p /usr/share/flatpak/remotes.d; \
    for i in 1 2 3; do \
        python3 -c "import urllib.request as u; u.urlretrieve('https://dl.flathub.org/repo/flathub.flatpakrepo', '/usr/share/flatpak/remotes.d/flathub.flatpakrepo')" && break; \
        sleep 5; \
    done; \
    test -s /usr/share/flatpak/remotes.d/flathub.flatpakrepo; \
    rm -f /usr/share/flatpak/remotes.d/fedora*.flatpakrepo \
          /etc/flatpak/remotes.d/fedora*.flatpakrepo

# 装驱动镜像时，桌面组会把 nvidia-gpu-firmware 和 nouveau 的 Vulkan ICD 带回来
# （它们挂在 hardware-support 组里），所以处理必须放在装桌面之后。
# 分两种情况：
#   620 走开源内核模块，GSP 固件只能由 nvidia-gpu-firmware 提供（开源模块不自带），
#       删了 Turing 及更新的卡直接起不来，必须留；
#   580 走闭源模块，驱动包自带固件（xorg-x11-drv-nvidia 里有 /usr/lib/firmware/nvidia/<版本>/gsp_*.bin），
#       Fedora 那个包只对 nouveau 有意义，删掉即可。
ARG BASE
RUN set -eux; \
    if compgen -G "/usr/lib/modules/*/extra/nvidia*" >/dev/null; then \
        case "$BASE" in \
          *-620-*) echo "620 用开源模块，保留 nvidia-gpu-firmware"; ;; \
          *) rpm -q nvidia-gpu-firmware >/dev/null 2>&1 && dnf5 -y remove --no-autoremove nvidia-gpu-firmware; ;; \
        esac; \
        rm -f /usr/share/vulkan/icd.d/nouveau_icd.*.json; \
        dnf5 -y clean all; \
    fi

# 中文输入法：ibus 框架保留（日韩 anthy/hangul、m17n 都不动），只把中文引擎换成 rime。
# rime 里中英切换是引擎内的状态机：Shift 一键切、空格直接把编码上屏，不用回车确认。
# 替换的三组都是"同一功能的另一种实现"，删掉不丢功能，白霜方案里有对应：
#   拼音 -> rime_frost（另有 6 种双拼）
#   注音 -> bopomofo / bopomofo_tw
#   仓颉 -> cangjie5
# 删除列表逐个用 rpm -q 探测：KDE/Budgie/COSMIC 有 13 个 ibus 包、GNOME 只有 8 个，
# 各家组里不一定装全，缺的跳过，不让 dnf 因为"包不存在"整条失败。
# Sway 的组里一个 ibus 包都没有（它本来就没有中文输入法），换无处可换，故排除；
# 哪天要给 Sway 配中文，那是"新装一套输入法 + 会话变量"，属于另一件事。
# 词库固定 1.0.6 并按 sha256 校验；解压后约 107 MB，方案里大量 lua 处理器，所以必须带 librime-lua
RUN set -eux; \
    if [ "$ENVIRONMENT" != "@sway-desktop-environment" ]; then \
        dnf5 -y install ibus-rime librime-lua; \
        gone=""; \
        for p in ibus-libpinyin libpinyin libpinyin-data ibus-chewing libchewing ibus-table-chinese-cangjie ibus-table-chinese ibus-table; do \
            rpm -q "$p" >/dev/null 2>&1 && gone="$gone $p"; \
        done; \
        if [ -n "$gone" ]; then dnf5 -y remove --no-autoremove $gone; fi; \
        python3 -c "import urllib.request as u; u.urlretrieve('https://github.com/gaboolic/rime-frost/releases/download/1.0.6/rime-frost-schemas.zip', '/tmp/rime-frost.zip')"; \
        echo "ef588b6ed789e07125869cc6612961de849b1947dc352e6a8364e91d67ce0a4a  /tmp/rime-frost.zip" | sha256sum -c -; \
        mkdir -p /usr/share/rime-data; \
        python3 -c "import zipfile; zipfile.ZipFile('/tmp/rime-frost.zip').extractall('/usr/share/rime-data')"; \
        rm -f /tmp/rime-frost.zip; \
        dnf5 -y clean all; \
    fi

# 装桌面时若带进了新内核，base 里编好的模块会失配，这里挡一下
RUN set -eux; \
    if compgen -G "/usr/lib/modules/*/extra/nvidia*" >/dev/null; then \
        kver="$(rpm -q kernel --qf '%{VERSION}-%{RELEASE}.%{ARCH}\n' | sort -V | tail -1)"; \
        test -n "$(find "/usr/lib/modules/$kver/extra" -name 'nvidia*.ko*' -print -quit)" || \
            { echo "驱动模块与当前内核 $kver 失配，base 镜像需要重建" >&2; exit 1; }; \
    fi

# 显示管理器都挂在 graphical.target 上，基底默认落在 multi-user
RUN systemctl set-default graphical.target

# Sway 首启装 Bazaar；其余桌面没有清单，ConditionPathExistsGlob 会直接跳过
RUN systemctl enable flatpak-preinstall.service

# 这个 timer 一有新镜像就自动应用并重启，不可变系统上不该由它决定时机
RUN systemctl mask bootc-fetch-apply-updates.timer

# 镜像里不能带固定 machine-id
RUN truncate -s 0 /etc/machine-id || rm -f /etc/machine-id

# 构建期残留清理：只碰 rpm 脚本在容器里留下、运行时没有意义的东西。
#   - dnf 的日志与元数据缓存（含 repos/*/countme 这类非目录文件）
#   - akmods 的编译日志
#   - /tmp、/var/tmp 里的临时文件
# 不碰 /run：构建容器里 /run/systemd/resolve/stub-resolv.conf 这类是运行时挂载点，
# rm 会报 "Device or resource busy"，set -e 直接把整轮构建打死；bootc 启动时 /run 挂的是
# tmpfs，镜像里带不带内容都不会被用上，清它没有收益，nonempty-run-tmp 那条接受。
# 清完再 dnf clean 会重建缓存目录，所以顺序是先 clean 再 rm。
RUN set -eux; \
    dnf5 -y clean all; \
    rm -f /var/log/dnf5.log* /var/log/dnf.log* /var/log/hawkey.log*; \
    rm -rf /var/log/akmods /var/lib/dnf /var/cache/* /tmp/* /var/tmp/*

# lint 开严格模式：--fatal-warnings 让 warning 也计入失败，同时用 --skip 把三条已知的
# 上游/打包层面事实豁免掉。这样"已知的三条不再挡路，未知的一条新 warning 直接让构建失败"。
#   sysusers         akmods 用户在 RPM Fusion 的 akmods 包里创建，但该包不带 sysusers.d 条目
#   var-tmpfiles     桌面组的上百个包各自在 /var 下建目录（/var/account、/var/cache/PackageKit…），
#                    要压下去得替每个包写 tmpfiles.d，不现实
#   nonempty-run-tmp 构建期 /run 下有包自己建的东西（/run/cups、/run/lock…）；bootc 启动时
#                    /run 是 tmpfs，清它没有收益，之前清 /run/* 还撞过 bind mount 报 EBUSY
# 上面那一步已清掉能清的部分（日志、dnf 缓存）。若哪天 --skip 之外冒出 warning，
# 构建会失败并在日志里点名 —— 那时的处理是查明根因，或者带着理由把这一条加进 --skip。
RUN bootc container lint --fatal-warnings --skip sysusers --skip var-tmpfiles --skip nonempty-run-tmp
