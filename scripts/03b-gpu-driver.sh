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
    exe as_user yay -S --noconfirm --needed --answerdiff=None --answerclean=None chwd-arch-git
fi

# ==============================================================================
# 2. 自动检测并安装驱动
# ==============================================================================
log "Running Automated Hardware Detection and Driver Installation..."
# -a 自动配置所有匹配的 PCI 设备
chwd -a

# 检查上一条命令是否成功
if [ $? -eq 0 ]; then
    success "Hardware drivers installed via chwd."
else
    warn "chwd encountered an error. Please check pacman logs."
fi

log "Module 03b completed."
