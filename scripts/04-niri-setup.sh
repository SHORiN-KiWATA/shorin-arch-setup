#!/bin/bash

# ==============================================================================
# 04-niri-setup.sh - Niri Desktop (Refactored & Pre-Verify)
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PARENT_DIR="$(dirname "$SCRIPT_DIR")"

source "$SCRIPT_DIR/00-utils.sh"
rm -f "$VERIFY_LIST"

check_root
detect_target_user
check_dm_conflict

grant_temp_sudo

critical_failure_handler() {
    local failed_reason="$1"
    trap - ERR
    echo -e "\n\033[0;31m[CRITICAL FAILURE] $failed_reason\033[0m\n"
    exit 1
}
trap 'critical_failure_handler "Script Error at Line $LINENO"' ERR

# ==============================================================================
# STEP 1: Install Meta Package & Initialize Environment
# ==============================================================================
section "Step 1/3" "Install Environment & Dotfiles"

# 主包依赖的 niri-shorin-fork-git 和官方 niri 冲突，install_desktop_pkgs 会在同一次事务里换掉它
install_desktop_pkgs shorin-niri-git

# 教程和 fish 的 y 用到 yazi。放在 init 之前，init 会隐藏它的图标
install_optional_pkgs yazi

# 调用 CLI 脚本完成初始化
log "Running shorinniri initialization..."
if ! exe as_user shorinniri init; then
    critical_failure_handler "shorinniri initialization failed. Aborting installer."
fi

# 放在 init 之后：init 失败时，以前的桌面还要用它的面板
disable_panel_services

# ==============================================================================
# STEP 2: Deploy Static Resources
# ==============================================================================
section "Step 2/3" "Static Resources"

log "Deploying wallpapers..."
WALLPAPER_SOURCE_DIR="$PARENT_DIR/resources/Wallpapers"
WALLPAPER_DIR="$HOME_DIR/Pictures/Wallpapers"
if [ -d "$WALLPAPER_SOURCE_DIR" ]; then
    force_copy "$WALLPAPER_SOURCE_DIR/." "$WALLPAPER_DIR"
fi

# ==============================================================================
# STEP 3: Display Manager & Cleanup
# ==============================================================================
section "Step 3/3" "Cleanup & Boot Configuration"

if [ "$SKIP_DM" = true ]; then
    log "Display Manager setup skipped."
else
    setup_ly niri
fi
trap - ERR
success "Module 04 completed successfully. Shorin Niri is ready!"
