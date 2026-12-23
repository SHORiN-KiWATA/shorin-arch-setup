#!/bin/bash

# ==============================================================================
# 04-niri-setup.sh - Niri Desktop (Refactored & Pre-Verify)
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PARENT_DIR="$(dirname "$SCRIPT_DIR")"

source "$SCRIPT_DIR/00-utils.sh"
VERIFY_LIST="/tmp/shorin_install_verify.list"
rm -f "$VERIFY_LIST"

check_root
detect_target_user
check_dm_conflict

SUDO_TEMP_FILE="/etc/sudoers.d/99_shorin_installer_temp"
echo "$TARGET_USER ALL=(ALL) NOPASSWD: ALL" >"$SUDO_TEMP_FILE"
chmod 440 "$SUDO_TEMP_FILE"

cleanup_sudo() { rm -f "$SUDO_TEMP_FILE"; }
trap cleanup_sudo EXIT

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

AUR_HELPER="paru"
CORE_PKG="shorin-niri-git"

echo "$CORE_PKG" >> "$VERIFY_LIST"

# 主包依赖的 niri-shorin-fork-git 和官方 niri 冲突，--noconfirm 不会替换，所以先换掉。
# 不先卸载：下载失败时系统里就没有 niri 了。
# 从软件源装时，由 --ask 4 让 pacman 同意替换；从 AUR 装时，paru 还要 --useask 才肯继续。
NIRI_PKG="niri-shorin-fork-git"
INSTALLED_NIRI=$(pacman -Qq niri 2>/dev/null || true)

if [[ -n "$INSTALLED_NIRI" && "$INSTALLED_NIRI" != "$NIRI_PKG" ]]; then
    log "Replacing $INSTALLED_NIRI with $NIRI_PKG..."
    if ! as_user "$AUR_HELPER" -S --noconfirm --needed --useask --ask 4 "$NIRI_PKG"; then
        critical_failure_handler "Failed to replace $INSTALLED_NIRI with $NIRI_PKG."
    fi
fi

# 1. 委托 AUR 助手安装大包
log "Installing $CORE_PKG and all its dependencies via AUR..."
if ! as_user "$AUR_HELPER" -S --noconfirm --needed "$CORE_PKG"; then
    critical_failure_handler "Failed to install '$CORE_PKG' from AUR."
fi

# 2. 安装教程和 fish 的 y 用到的 yazi。放在 init 之前，init 会隐藏它的图标
EXTRA_PKGS="yazi"
echo "$EXTRA_PKGS" >> "$VERIFY_LIST"

# 装着 yazi-git 时不再装，两者冲突
if ! pacman -T "$EXTRA_PKGS" >/dev/null; then
    log "Installing $EXTRA_PKGS..."
    if ! as_user "$AUR_HELPER" -S --noconfirm --needed "$EXTRA_PKGS"; then
        critical_failure_handler "Failed to install $EXTRA_PKGS"
    fi
fi

# 3. 调用 CLI 脚本完成初始化
log "Running shorinniri initialization..."
if ! exe as_user shorinniri init; then
    critical_failure_handler "shorinniri initialization failed. Aborting installer."
fi

# ==============================================================================
# STEP 2: Deploy Static Resources
# ==============================================================================
section "Step 2/3" "Static Resources"

log "Deploying wallpapers..."
WALLPAPER_SOURCE_DIR="$PARENT_DIR/resources/Wallpapers"
WALLPAPER_DIR="$HOME_DIR/Pictures/Wallpapers"
if [ -d "$WALLPAPER_SOURCE_DIR" ]; then
    as_user mkdir -p "$WALLPAPER_DIR"
    force_copy "$WALLPAPER_SOURCE_DIR/." "$WALLPAPER_DIR/"
    chown -R "$TARGET_USER:" "$WALLPAPER_DIR"
fi

# ==============================================================================
# STEP 3: Display Manager & Cleanup
# ==============================================================================
section "Step 3/3" "Cleanup & Boot Configuration"

if [ "$SKIP_DM" = true ]; then
    log "Display Manager setup skipped."
else
    setup_ly
fi
rm -f "$SUDO_TEMP_FILE"
trap - ERR
success "Module 04 completed successfully. Shorin Niri is ready!"
