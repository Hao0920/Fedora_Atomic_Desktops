# image-builder 的 ISO 元数据，构建时被拷进 /usr/lib/image-builder/bootc/iso.yaml
# ${kernelpath} / ${initrdpath} / ${root} 由 image-builder 在生成 grub 菜单时替换，
# 这里必须用反斜杠转义，否则会被当成未定义变量。
# inst.graphical：进 anaconda 图形安装界面（F45 的 anaconda 仍带这个 target）。
# 想走纯文本安装界面就把 inst.graphical 换成 inst.text。
label: "Fedora-bootc-Installer"
grub2:
  timeout: 10
  entries:
    - name: "Install Fedora Atomic Desktops (bootc, offline)"
      linux: \${kernelpath} \${root} inst.graphical
      initrd: \${initrdpath}
