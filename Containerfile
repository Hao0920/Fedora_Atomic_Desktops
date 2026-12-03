FROM quay.io/fedora/fedora-bootc:45

# 装哪套桌面由构建参数决定，五个镜像共用这一份
ARG ENVIRONMENT=@kde-desktop-environment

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

# 桌面环境，由 --build-arg ENVIRONMENT 指定
RUN dnf5 -y install "$ENVIRONMENT" && \
    dnf5 -y clean all

# 显示管理器都挂在 graphical.target 上，基底默认落在 multi-user
RUN systemctl set-default graphical.target

# 这个 timer 一有新镜像就自动应用并重启，不可变系统上不该由它决定时机
RUN systemctl mask bootc-fetch-apply-updates.timer

# 镜像里不能带固定 machine-id
RUN truncate -s 0 /etc/machine-id || rm -f /etc/machine-id

RUN bootc container lint
