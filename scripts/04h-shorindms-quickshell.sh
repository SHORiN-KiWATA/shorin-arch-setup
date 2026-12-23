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
VERIFY_LIST="/tmp/shorin_install_verify.list"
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
SUDO_TEMP_FILE="/etc/sudoers.d/99_shorin_installer_temp"
echo "$TARGET_USER ALL=(ALL) NOPASSWD: ALL" > "$SUDO_TEMP_FILE"
chmod 440 "$SUDO_TEMP_FILE"

cleanup_sudo() {
    if [[ -f "$SUDO_TEMP_FILE" ]]; then
        rm -f "$SUDO_TEMP_FILE"
        log "Security: Temporary sudo privileges revoked."
    fi
}
trap cleanup_sudo EXIT

critical_failure_handler() {
    local failed_reason="$1"
    trap - ERR
    echo -e "\n\033[0;31m[CRITICAL FAILURE] $failed_reason\033[0m\n"
    # 这里省略了你原有的报错大框框，保持原有逻辑即可
    exit 1
}
trap 'critical_failure_handler "Script Error at Line $LINENO"' ERR

AUR_HELPER="paru"

# ==============================================================================
# STEP 1: Pre-requisites Installation
# ==============================================================================
section "Shorin DMS" "Installing Pre-requisites"

# 要在主包之前单独安装：niri 依赖虚拟包 xdg-desktop-portal-impl，--noconfirm 会选
# 按字母排第一个的提供者 xdg-desktop-portal-cosmic，多装一套用不上的 COSMIC 组件。
PRE_PKGS="xdg-desktop-portal-gnome"

log "Generating verify list for pre-requisites..."
echo "$PRE_PKGS" | tr ' ' '\n' >> "$VERIFY_LIST"

log "Installing pre-requisites explicitly..."
if ! as_user "$AUR_HELPER" -S --noconfirm --needed $PRE_PKGS; then
    critical_failure_handler "Failed to install pre-requisites: $PRE_PKGS"
fi

# ==============================================================================
# STEP 2: Core Meta Environment
# ==============================================================================
section "Shorin DMS" "Installing Core Environment"
CORE_PKG="shorin-dux-niri-git"

echo "$CORE_PKG" >> "$VERIFY_LIST"

log "Installing $CORE_PKG environment via AUR..."
if ! as_user "$AUR_HELPER" -S --noconfirm --needed "$CORE_PKG"; then
    critical_failure_handler "Failed to install $CORE_PKG"
fi

# 教程和 fish 的 y 用到 yazi。放在 init 之前，init 会隐藏它的图标
EXTRA_PKGS="yazi"
echo "$EXTRA_PKGS" >> "$VERIFY_LIST"

# 装着 yazi-git 时不再装，两者冲突
if ! pacman -T "$EXTRA_PKGS" >/dev/null; then
    log "Installing $EXTRA_PKGS..."
    if ! as_user "$AUR_HELPER" -S --noconfirm --needed "$EXTRA_PKGS"; then
        critical_failure_handler "Failed to install $EXTRA_PKGS"
    fi
fi

# ==============================================================================
# STEP 3: Initialize Dotfiles & Environment
# ==============================================================================
log "Initializing User Dotfiles and Environment..."
if ! exe as_user shorindms init; then
    critical_failure_handler "shorindms initialization failed. Aborting installer."
fi

# ==============================================================================
# STEP 4: Static Resources
# ==============================================================================
section "Shorin DMS" "Wallpapers"

log "Deploying wallpapers..."
WALLPAPER_SOURCE_DIR="$PARENT_DIR/resources/Wallpapers"
WALLPAPER_DIR="$HOME_DIR/Pictures/Wallpapers"
if [ -d "$WALLPAPER_SOURCE_DIR" ]; then
    as_user mkdir -p "$WALLPAPER_DIR"
    force_copy "$WALLPAPER_SOURCE_DIR/." "$WALLPAPER_DIR/"
    chown -R "$TARGET_USER:" "$WALLPAPER_DIR"
fi

# ==============================================================================
# Finalization & Display Manager
# ==============================================================================
section "Final" "Display Manager"

if [ "$SKIP_DM" = true ]; then
    log "Display Manager setup skipped."
else
    log "Installing DMS greeter..."
    if ! exe as_user "$AUR_HELPER" -S --noconfirm --needed dux-greeter-bin; then
        critical_failure_handler "Failed to install dux-greeter-bin"
    fi

    # 必须指定 --compositor：装有多个合成器时，--yes 不会选择，而是直接报错退出
    if ! DMS_PRIVESC=sudo exe as_user dms-greeter install --yes --compositor niri < /dev/null; then
        critical_failure_handler "Failed to configure the DMS greeter."
    fi
fi

success "Shorin DMS Niri Installation Complete!"
