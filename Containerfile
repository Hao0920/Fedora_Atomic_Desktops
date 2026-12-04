# 桌面镜像：在 base 镜像之上只装 comps 环境组。
# BASE 可以是上游 fedora-bootc（不带驱动），也可以是 Containerfile.nvidia 产出的驱动 base 镜像
ARG BASE=quay.io/fedora/fedora-bootc:45

FROM ${BASE}

# 装哪套桌面由构建参数决定，五个镜像共用这一份
ARG ENVIRONMENT=@kde-desktop-environment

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
RUN set -eux; \
    dnf5 -y install "$ENVIRONMENT"; \
    dnf5 -y clean all

# 装驱动镜像时，桌面组会把 nvidia-gpu-firmware 和 nouveau 的 Vulkan ICD 带回来
# （它们挂在 hardware-support 组里），所以删除必须放在装桌面之后
RUN set -eux; \
    if compgen -G "/usr/lib/modules/*/extra/nvidia*" >/dev/null; then \
        rpm -q nvidia-gpu-firmware >/dev/null 2>&1 && dnf5 -y remove nvidia-gpu-firmware; \
        rpm -q nvidia-gpu-firmware >/dev/null 2>&1 && dnf5 -y remove --no-autoremove nvidia-gpu-firmware; \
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

# 这个 timer 一有新镜像就自动应用并重启，不可变系统上不该由它决定时机
RUN systemctl mask bootc-fetch-apply-updates.timer

# 镜像里不能带固定 machine-id
RUN truncate -s 0 /etc/machine-id || rm -f /etc/machine-id

# 归一化文件时间戳，让相同输入的层内容字节一致，未变的层才能被 registry 去重
# 社区做法，官方无对应条文；单独用不减体积，只保证"没变的层下次摘要不变"
RUN find /usr -xdev -type f -exec touch -h -d '2020-01-01 00:00:00' {} +

RUN bootc container lint
