FROM quay.io/fedora/fedora-bootc:45

# /opt 指向 /var/opt，否则开机后往 /opt 写东西会失败（/ 是只读的）
RUN rmdir /opt && ln -s -T /var/opt /opt

# 部分包的安装脚本需要这个目录存在
RUN mkdir -p /var/roothome

# dnf5 的 config-manager 等子命令在这个包里，基底没带
RUN dnf5 -y install dnf5-plugins

# rpmfusion：NVIDIA 和 ffmpeg 只在这里
RUN dnf5 -y install \
      https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-45.noarch.rpm \
      https://mirrors.rpmfusion.org/nonfree/fedora/rpmfusion-nonfree-release-45.noarch.rpm

# KDE 桌面环境
RUN dnf5 -y install @kde-desktop-environment

# 镜像里不能带固定 machine-id
RUN truncate -s 0 /etc/machine-id || rm -f /etc/machine-id

RUN bootc container lint
