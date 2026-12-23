#!/bin/bash
# 04c-dms-quickshell.sh

# 1. 引用工具库
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PARENT_DIR="$(dirname "$SCRIPT_DIR")"
if [[ -f "$SCRIPT_DIR/00-utils.sh" ]]; then
    source "$SCRIPT_DIR/00-utils.sh"
else
    echo "Error: 00-utils.sh not found in $SCRIPT_DIR."
    exit 1
fi

# ==============================================================================
#  核心辅助函数定义
# ==============================================================================

VERIFY_LIST="/tmp/shorin_install_verify.list"
rm -f "$VERIFY_LIST"

log "Installing DMS..."
# ==============================================================================
#  Identify User & DM Check
# ==============================================================================
log "Identifying user..."
detect_target_user

if [[ -z "$TARGET_USER" || ! -d "$HOME_DIR" ]]; then
    error "Target user invalid or home directory does not exist."
    exit 1
fi

info_kv "Target" "$TARGET_USER"

# DM Check
check_dm_conflict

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

log "Target user for DMS installation: $TARGET_USER"

# 下载并执行安装脚本
INSTALLER_SCRIPT="/tmp/dms_install.sh"
DMS_URL="https://install.duxlabs.dev"

log "Downloading DMS installer wrapper..."
# 上次中断留下的文件属于目标用户，fs.protected_regular 不允许 root 在 /tmp 里覆盖它，所以先删除
rm -f "$INSTALLER_SCRIPT"
if curl -fsSL "$DMS_URL" -o "$INSTALLER_SCRIPT"; then
    chmod +x "$INSTALLER_SCRIPT"
    chown "$TARGET_USER" "$INSTALLER_SCRIPT"
    
    log "Executing DMS installer as user ($TARGET_USER)..."
    # 给出 --compositor 和 --term 后 duxinstall 会无人值守运行，可选组件（包括登录管理器 dux-greeter）默认不安装。
    # 已有的 niri、kitty 配置默认会被保留，这样装完没有 DMS 的快捷键，所以用 --replace-configs 换成 DMS 的配置。
    if as_user bash -c "cd ~ && $INSTALLER_SCRIPT --compositor niri --term kitty --replace-configs niri,kitty --yes" \
        && command -v dms &>/dev/null && command -v niri &>/dev/null; then
        success "DMS installed successfully."
        # 上游替换之前会把原来的文件备份成 <文件名>.backup.<日期_时间>，这次的备份一定比刚下载的安装脚本新。
        find -H "$HOME_DIR/.config/niri" "$HOME_DIR/.config/kitty" -maxdepth 1 -name '*.backup.*' -newer "$INSTALLER_SCRIPT" |
            while read -r backup; do
                log "Your previous config was replaced. Backup: $backup"
            done
    else
        error "FATAL: The official DMS installer did not finish. You may need to install it manually."
        write_log "FATAL" "DMS installer failed, or dms/niri command missing."
        exit 1
    fi
    rm -f "$INSTALLER_SCRIPT"
else
    error "Failed to download DMS installer script from $DMS_URL."
    exit 1
fi


# ==============================================================================
#  dms 随图形化环境自动启动
# ==============================================================================
section "Config" "dms autostart"

DMS_AUTOSTART_LINK="$HOME_DIR/.config/systemd/user/niri.service.wants/dms.service"
DMS_NIRI_CONFIG_FILE="$HOME_DIR/.config/niri/config.kdl"

if [[ -L "$DMS_AUTOSTART_LINK" ]]; then
    log "Detect DMS systemd service enabled, disabling ...."
    rm -f "$DMS_AUTOSTART_LINK"
fi

if ! grep -E -q "^[[:space:]]*spawn-at-startup.*dms.*run" "$DMS_NIRI_CONFIG_FILE"; then
    log "Enabling DMS autostart in niri config.kdl..."
    echo 'spawn-at-startup "dms" "run"' >> "$DMS_NIRI_CONFIG_FILE"
else
    log "DMS autostart already exists in niri config.kdl, skipping."
fi

# ==============================================================================
#  fcitx5 configuration and locale
# ==============================================================================
section "Config" "input method"

# fcitx5 is started by its XDG autostart entry (org.fcitx.Fcitx5.desktop). Don't add a
# spawn-at-startup for it: a second instance racing the first leaves niri without an input method.

if grep -q "^[[:space:]]*environment[[:space:]]*{" "$DMS_NIRI_CONFIG_FILE"; then
    log "Existing environment block found. Injecting fcitx variables..."
    if ! grep -q 'XMODIFIERS "@im=fcitx"' "$DMS_NIRI_CONFIG_FILE"; then
        sed -i '/^[[:space:]]*environment[[:space:]]*{/a \    LC_CTYPE "en_US.UTF-8"\n    XMODIFIERS "@im=fcitx"\n    QT_IM_MODULES "wayland;fcitx"\n    QT_IM_MODULE "fcitx"\n    SDL_IM_MODULE "fcitx"\n    LANG "zh_CN.UTF-8"' "$DMS_NIRI_CONFIG_FILE"
    else
        log "Environment variables for fcitx already exist, skipping."
    fi
else
    log "No environment block found. Appending new block..."
    cat << EOT >> "$DMS_NIRI_CONFIG_FILE"

environment {
    LC_CTYPE "en_US.UTF-8"
    XMODIFIERS "@im=fcitx"
    QT_IM_MODULES "wayland;fcitx"
    QT_IM_MODULE "fcitx"
    SDL_IM_MODULE "fcitx"
    LANGUAGE "zh_CN.UTF-8"
    LANG "zh_CN.UTF-8"
}
EOT
fi

chown -R "$TARGET_USER:" "$PARENT_DIR/quickshell-dotfiles"

force_copy "$PARENT_DIR/quickshell-dotfiles/." "$HOME_DIR/"

# ==============================================================================
# filemanager
# ==============================================================================
section "Config" "file manager"

log "Configuring nautilus"
FM_PKGS="ffmpegthumbnailer gvfs-smb nautilus-open-any-terminal  xdg-terminal-exec file-roller gnome-keyring gst-plugins-base gst-plugins-good gst-libav nautilus icoextract python-pillow rime-wanxiang-gram-zh-hans"
echo "$FM_PKGS" >> "$VERIFY_LIST"
exe as_user paru -S --noconfirm --needed $FM_PKGS
# 默认终端处理
if ! grep -qs "kitty" "$HOME_DIR/.config/xdg-terminals.list"; then
    echo 'kitty.desktop' | as_user tee -a "$HOME_DIR/.config/xdg-terminals.list" >/dev/null
fi

# if [ ! -f /usr/local/bin/gnome-terminal ] || [ -L /usr/local/bin/gnome-terminal ]; then
#   exe ln -sf /usr/bin/kitty /usr/local/bin/gnome-terminal
# fi
sudo -u "$TARGET_USER" dbus-run-session gsettings set com.github.stunkymonkey.nautilus-open-any-terminal terminal kitty

as_user mkdir -p "$HOME_DIR/Templates"
as_user touch "$HOME_DIR/Templates/new"
as_user touch "$HOME_DIR/Templates/new.sh"
if ! grep -q '^#!' "$HOME_DIR/Templates/new.sh"; then
    as_user bash -c "echo '#!/bin/bash' >> '$HOME_DIR/Templates/new.sh'"
fi
chown -R "$TARGET_USER:" "$HOME_DIR/Templates"

configure_nautilus_user

# ==============================================================================
#  screenshare
# ==============================================================================
section "Config" "screenshare"

echo "xdg-desktop-portal-gnome" >> "$VERIFY_LIST"
exe pacman -S --noconfirm --needed xdg-desktop-portal-gnome

# ==============================================================================
#  Dispaly Manager
# ==============================================================================
section "Config" "Dispaly Manager"

if [ "$SKIP_DM" = true ]; then
    log "Display Manager setup skipped (Conflict found or user opted out)."
    warn "You will need to start your session manually from the TTY."
else
    setup_ly
fi


log "Module 04c completed."
