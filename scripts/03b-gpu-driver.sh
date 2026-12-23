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
if command -v chwd >/dev/null 2>&1; then
    log "chwd command already exists, skipping installation."
else
    log "Installing chwd-arch-git from AUR..."
    if ! exe as_user yay -S --noconfirm --needed --answerdiff=None --answerclean=None chwd-arch-git; then
        warn "chwd could not be installed, so no hardware drivers were installed. To install them later, run: yay -S chwd-arch-git && sudo chwd -a"
        exit 0
    fi
fi

# ==============================================================================
# 2. 自动检测并安装驱动
# ==============================================================================
log "Running Automated Hardware Detection and Driver Installation..."
# -a 自动配置所有匹配的 PCI 设备，没有需要装的驱动时也返回 0。它碰到第一个失败的配置就停止，
# 失败的可能是显卡，也可能是掌机、电源管理等配置，所以只警告，并列出没有装上的
if exe chwd -a; then
    success "Hardware drivers installed via chwd."
else
    # 每个设备的表格里，第一行就是 -a 要装的配置
    MISSING=$(comm -23 <(chwd --list | awk '/^╞/ { getline; print $2 }' | sort -u) \
        <(chwd --list-installed | awk '/^│/ { print $2 }' | sort -u) | xargs)
    warn "These chwd hardware profiles were not installed: ${MISSING:-unknown}. To try again later, run: sudo chwd -a"
fi

log "Module 03b completed."
