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

#--------------sudo temp file--------------------#
SUDO_TEMP_FILE="/etc/sudoers.d/99_shorin_installer_temp"
echo "$TARGET_USER ALL=(ALL) NOPASSWD: ALL" >"$SUDO_TEMP_FILE"
chmod 440 "$SUDO_TEMP_FILE"
log "Temp sudo file created..."

cleanup_sudo() {
    if [ -f "$SUDO_TEMP_FILE" ]; then
        rm -f "$SUDO_TEMP_FILE"
        log "Security: Temporary sudo privileges revoked."
    fi
}
trap cleanup_sudo EXIT

# ==============================================================================
# 1. 安装你的专属硬件检测工具
# ==============================================================================
if command -v chwd >/dev/null 2>&1; then
    log "chwd command already exists, skipping installation."
else
    log "Installing chwd-arch-git from AUR..."
    if ! exe as_user yay -S --noconfirm --needed --answerdiff=None --answerclean=None chwd-arch-git; then
        error "Failed to install chwd. Run the installer again, or leave out 'Hardware Drivers' in the menu."
        exit 1
    fi
fi

# ==============================================================================
# 2. 自动检测并安装驱动
# ==============================================================================
log "Running Automated Hardware Detection and Driver Installation..."
# -a 自动配置所有匹配的 PCI 设备。没有需要装的驱动时也返回 0，返回非 0 就是真的失败了
if exe chwd -a; then
    success "Hardware drivers installed via chwd."
else
    # 不能只警告：装完会清屏并重启，用户看不到，而缺少显卡驱动时桌面可能打不开
    error "chwd failed to install the drivers. Run the installer again, or leave out 'Hardware Drivers' in the menu."
    exit 1
fi

log "Module 03b completed."
