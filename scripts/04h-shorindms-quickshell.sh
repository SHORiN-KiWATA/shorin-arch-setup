#!/bin/bash

# ==============================================================================
# 04-dms-setup.sh - DMS Desktop (Pre-install separated + Pre-Verify)
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PARENT_DIR="$(dirname "$SCRIPT_DIR")"

if [[ -f "$SCRIPT_DIR/00-utils.sh" ]]; then
    source "$SCRIPT_DIR/00-utils.sh"
else
    echo "Error: 00-utils.sh not found in $SCRIPT_DIR."
    exit 1
fi

check_root
rm -f "$VERIFY_LIST"

# --- Identify User & DM Check ---
log "Identifying target user..."
detect_target_user


if [[ -z "$TARGET_USER" || ! -d "$HOME_DIR" ]]; then
    error "Target user invalid or home directory does not exist."
    exit 1
fi

info_kv "Target User" "$TARGET_USER"
check_dm_conflict
log "DM Check result $SKIP_DM"
# --- Temporary Sudo Privileges ---
log "Granting temporary sudo privileges..."
grant_temp_sudo

critical_failure_handler() {
    local failed_reason="$1"
    trap - ERR
    echo -e "\n\033[0;31m[CRITICAL FAILURE] $failed_reason\033[0m\n"
    # 这里省略了你原有的报错大框框，保持原有逻辑即可
    exit 1
}
trap 'critical_failure_handler "Script Error at Line $LINENO"' ERR

# ==============================================================================
# STEP 1: Pre-requisites Installation
# ==============================================================================
section "Shorin DMS" "Installing Pre-requisites"

# 要在主包之前单独安装：niri 依赖虚拟包 xdg-desktop-portal-impl，--noconfirm 会选
# 按字母排第一个的提供者 xdg-desktop-portal-cosmic，多装一套用不上的 COSMIC 组件。
install_desktop_pkgs xdg-desktop-portal-gnome

# ==============================================================================
# STEP 2: Core Meta Environment
# ==============================================================================
section "Shorin DMS" "Installing Core Environment"
install_desktop_pkgs shorin-dux-niri-git

# 教程和 fish 的 y 用到 yazi。放在 init 之前，init 会隐藏它的图标
install_optional_pkgs yazi

# ==============================================================================
# STEP 3: Initialize Dotfiles & Environment
# ==============================================================================
log "Initializing User Dotfiles and Environment..."
if ! exe as_user shorindms init; then
    critical_failure_handler "shorindms initialization failed. Aborting installer."
fi

# 放在 init 之后：init 失败时，以前的桌面还要用它的面板
disable_panel_services

# ==============================================================================
# STEP 4: Static Resources
# ==============================================================================
section "Shorin DMS" "Wallpapers"

log "Deploying wallpapers..."
WALLPAPER_SOURCE_DIR="$PARENT_DIR/resources/Wallpapers"
WALLPAPER_DIR="$HOME_DIR/Pictures/Wallpapers"
if [ -d "$WALLPAPER_SOURCE_DIR" ]; then
    force_copy "$WALLPAPER_SOURCE_DIR/." "$WALLPAPER_DIR"
fi

# ==============================================================================
# Finalization & Display Manager
# ==============================================================================
section "Final" "Display Manager"

if [ "$SKIP_DM" = true ]; then
    log "Display Manager setup skipped."
else
    log "Installing DMS greeter..."
    install_desktop_pkgs dux-greeter-bin

    # 必须指定 --compositor：装有多个合成器时，--yes 不会选择，而是直接报错退出
    if ! DMS_PRIVESC=sudo exe as_user dms-greeter install --yes --compositor niri < /dev/null; then
        critical_failure_handler "Failed to configure the DMS greeter."
    fi
fi

success "Shorin DMS Niri Installation Complete!"
