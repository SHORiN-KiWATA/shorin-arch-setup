#!/bin/bash

# ==============================================================================
# 03b-gpu-driver.sh GPU Driver Installer (Powered by chwd)
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ -f "$SCRIPT_DIR/00-utils.sh" ]; then
    source "$SCRIPT_DIR/00-utils.sh"
else
    echo "Error: 00-utils.sh not found."
    exit 1
fi

check_root

section "Phase 2b" "GPU Driver Setup"

detect_target_user

if [[ -z "$TARGET_USER" ]] || ! id "$TARGET_USER" &>/dev/null; then
    error "Target user is missing. Run 02a-user.sh before 03b-gpu-driver.sh."
    exit 1
fi

grant_temp_sudo

# ==============================================================================
# 1. 安装你的专属硬件检测工具
# ==============================================================================
# 已经装了也要运行：旧版 chwd 不认识 --build-user。已经是最新版时，--needed 会跳过。
# 不看 yay 的返回值，只看 chwd 能不能用：已经是新版时，连不上 AUR 也返回非 0；源里还是旧版时却返回 0。
log "Installing or updating chwd-arch-git..."
exe as_user yay -S --noconfirm --needed --answerdiff=None --answerclean=None chwd-arch-git
if ! chwd --help 2>/dev/null | grep -q -- --build-user; then
    warn "chwd is missing or too old, so the hardware drivers were not installed this time. To install them later, run: sudo pacman -Syu && yay -S chwd-arch-git && sudo chwd -a"
    exit 0
fi

# 后面不再需要免密 sudo：chwd 由 root 运行，只在编译 AUR 包时换成目标用户
rm -f "$SUDO_TEMP_FILE"

# ==============================================================================
# 2. 自动检测并安装驱动
# ==============================================================================
# 上次运行时如果在写入驱动的途中按了 Ctrl+C，pacman 会认为驱动已经装好，这次不再编译内核模块、
# 更新 initramfs。所以装驱动之前就有 DKMS 源码时，后面补做一次，已经编译好的会跳过。
HAD_DKMS=$(compgen -G "/usr/src/*/dkms.conf")

log "Running Automated Hardware Detection and Driver Installation..."
# -a 自动配置所有匹配的 PCI 设备，没有需要装的驱动时也返回 0。它碰到第一个失败的配置就停止，
# 失败的可能是显卡，也可能是掌机、电源管理等配置，所以只警告，并列出没有装上的
if exe chwd -a --build-user "$TARGET_USER"; then
    success "Hardware drivers installed via chwd."
else
    # 每个设备的表格里，第一行就是 -a 要装的配置
    MISSING=$(comm -23 <(chwd --list | awk '/^╞/ { getline; print $2 }' | sort -u) \
        <(chwd --list-installed | awk '/^│/ { print $2 }' | sort -u) | xargs)
    warn "These chwd hardware profiles were not installed: ${MISSING:-unknown}. To try again later, run: sudo pacman -Syu && sudo chwd -a"
fi

if [ -n "$HAD_DKMS" ] && command -v dkms >/dev/null && command -v mkinitcpio >/dev/null; then
    log "Checking the kernel modules of the drivers that were installed before..."
    # pacman 的钩子用的就是这个脚本，它从标准输入读取不带开头斜杠的路径
    (cd / && printf '%s\n' usr/src/*/dkms.conf) | exe /usr/share/libalpm/scripts/dkms install
    exe mkinitcpio -P || warn "The initramfs could not be updated. Before you restart the computer, run: sudo mkinitcpio -P"
fi

# 编译失败时，pacman 的钩子和上面的脚本都返回 0，所以自己核对。它们只为自己和 headers 都
# 装了的内核编译，所以只核对这些内核。
if command -v dkms >/dev/null; then
    KERNELS=$(for dir in /usr/lib/modules/*; do [ -d "$dir/kernel" ] && [ -d "$dir/build/include" ] && basename "$dir"; done)
    for conf in $(compgen -G "/usr/src/*/dkms.conf"); do
        module=$(basename "${conf%/dkms.conf}")
        module="${module%-*}/${module##*-}"
        [ -n "$KERNELS" ] ||
            warn "The kernel module $module was not built, because the headers of your kernel are not installed, so this driver will not work. Install them, for example linux-headers for the kernel linux."
        for kernel in $KERNELS; do
            dkms status "$module" -k "$kernel" | grep -q ': installed' ||
                warn "The kernel module $module could not be built for the kernel $kernel, so this driver will not work with it. To try again and see the reason, run: sudo dkms install $module -k $kernel"
        done
    done
fi

log "Module 03b completed."
