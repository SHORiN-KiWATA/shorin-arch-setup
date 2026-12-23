#!/bin/bash
# 04c-quickshell-setup.sh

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

log "Target user for DMS installation: $TARGET_USER"

# 下载并执行安装脚本
INSTALLER_SCRIPT="/tmp/dms_install.sh"
DMS_URL="https://install.duxlabs.dev"

log "Downloading DMS installer wrapper..."
if curl -fsSL "$DMS_URL" -o "$INSTALLER_SCRIPT"; then
    chmod +x "$INSTALLER_SCRIPT"
    chown "$TARGET_USER" "$INSTALLER_SCRIPT"
    
    log "Executing DMS installer as user ($TARGET_USER)..."
    log "NOTE: The installer is interactive. Choose niri as the window manager: the input method, file manager and screen sharing are only configured for niri."
    # duxinstall 的界面在安装失败、用户中途退出时也返回 0，所以还要检查 dms 命令是否存在。
    if runuser -u "$TARGET_USER" -- env DMS_PRIVESC=sudo bash -c "cd ~ && $INSTALLER_SCRIPT" && command -v dms &>/dev/null; then
        success "DMS installed successfully."
    else
        error "FATAL: The official DMS installer did not finish. You may need to install it manually."
        write_log "FATAL" "DMS installer failed or dms command missing."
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

DMS_NIRI_INSTALLED="false"

if command -v niri &>/dev/null; then
    DMS_NIRI_INSTALLED="true"
    if [[ ! -f "$DMS_NIRI_CONFIG_FILE" ]]; then
        error "FATAL: $DMS_NIRI_CONFIG_FILE not found. The DMS installer quit before deploying its niri config."
        write_log "FATAL" "DMS niri config missing."
        exit 1
    fi
else
    log "No Niri session detected; skipping compositor-specific DMS customizations."
fi

if [[ "$DMS_NIRI_INSTALLED" == "true" ]]; then
    if ! grep -E -q "^[[:space:]]*spawn-at-startup.*dms.*run" "$DMS_NIRI_CONFIG_FILE"; then
        log "Enabling DMS autostart in niri config.kdl..."
        echo 'spawn-at-startup "dms" "run"' >> "$DMS_NIRI_CONFIG_FILE"
        echo 'spawn-at-startup "xhost" "+si:localuser:root"' >> "$DMS_NIRI_CONFIG_FILE"
    else
        log "DMS autostart already exists in niri config.kdl, skipping."
    fi
fi

# ==============================================================================
#  fcitx5 configuration and locale
# ==============================================================================
section "Config" "input method"

if [[ "$DMS_NIRI_INSTALLED" == "true" ]]; then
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
fi
# ==============================================================================
# filemanager
# ==============================================================================
section "Config" "file manager"

if [[ "$DMS_NIRI_INSTALLED" == "true" ]]; then
    log "DMS niri detected, configuring nautilus"
    FM_PKGS="ffmpegthumbnailer gvfs-smb nautilus-open-any-terminal  xdg-terminal-exec file-roller gnome-keyring gst-plugins-base gst-plugins-good gst-libav nautilus icoextract python-pillow rime-wanxiang-gram-zh-hans"
    echo "$FM_PKGS" >> "$VERIFY_LIST"
    exe as_user paru -S --noconfirm --needed $FM_PKGS
    # 默认终端处理：用户在 DMS 安装器里选的终端记录在 90-dms.conf
    DMS_TERMINAL=$(sed -n 's/^TERMINAL=//p' "$HOME_DIR/.config/environment.d/90-dms.conf")
    case "$DMS_TERMINAL" in
        ghostty) DMS_TERMINAL_DESKTOP="com.mitchellh.ghostty.desktop" ;;
        alacritty) DMS_TERMINAL_DESKTOP="Alacritty.desktop" ;;
        *) DMS_TERMINAL="kitty"; DMS_TERMINAL_DESKTOP="kitty.desktop" ;;
    esac
    if ! grep -qs "$DMS_TERMINAL_DESKTOP" "$HOME_DIR/.config/xdg-terminals.list"; then
        echo "$DMS_TERMINAL_DESKTOP" | as_user tee -a "$HOME_DIR/.config/xdg-terminals.list" >/dev/null
    fi
    
    # if [ ! -f /usr/local/bin/gnome-terminal ] || [ -L /usr/local/bin/gnome-terminal ]; then
    #   exe ln -sf /usr/bin/kitty /usr/local/bin/gnome-terminal
    # fi
    sudo -u "$TARGET_USER" dbus-run-session gsettings set com.github.stunkymonkey.nautilus-open-any-terminal terminal "$DMS_TERMINAL"
    
    as_user mkdir -p "$HOME_DIR/Templates"
    as_user touch "$HOME_DIR/Templates/new"
    as_user touch "$HOME_DIR/Templates/new.sh"
    if ! grep -q '^#!' "$HOME_DIR/Templates/new.sh"; then
        as_user bash -c "echo '#!/bin/bash' >> '$HOME_DIR/Templates/new.sh'"
    fi
    chown -R "$TARGET_USER:" "$HOME_DIR/Templates"
    
    configure_nautilus_user
    
fi

# ==============================================================================
#  screenshare
# ==============================================================================
section "Config" "screenshare"

if [[ "$DMS_NIRI_INSTALLED" == "true" ]]; then
    log "DMS niri detected, configuring xdg-desktop-portal"
    echo "xdg-desktop-portal-gnome" >> "$VERIFY_LIST"
    exe pacman -S --noconfirm --needed xdg-desktop-portal-gnome
    if ! grep -q '/usr/lib/xdg-desktop-portal-gnome' "$DMS_NIRI_CONFIG_FILE"; then
        log "Configuring environment in niri config.kdl"
        echo 'spawn-sh-at-startup "dbus-update-activation-environment --systemd WAYLAND_DISPLAY XDG_CURRENT_DESKTOP=niri & /usr/lib/xdg-desktop-portal-gnome"' >> "$DMS_NIRI_CONFIG_FILE"
    fi
fi

# ==============================================================================
#  Dispaly Manager
# ==============================================================================
section "Config" "Dispaly Manager"

log "Cleaning up legacy TTY autologin configs..."
rm -f /etc/systemd/system/getty@tty1.service.d/autologin.conf 2>/dev/null

if [ "$SKIP_DM" = true ]; then
    log "Display Manager setup skipped (Conflict found or user opted out)."
    warn "You will need to start your session manually from the TTY."
else
    setup_ly
fi


log "Module 04c completed."
