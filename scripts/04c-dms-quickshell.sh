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

grant_temp_sudo

log "Target user for DMS installation: $TARGET_USER"

# 下载并执行安装脚本
INSTALLER_SCRIPT="/tmp/dms_install.sh"
DMS_URL="https://install.duxlabs.dev"

log "Downloading DMS installer wrapper..."
# 上次中断留下的文件属于目标用户，fs.protected_regular 不允许 root 在 /tmp 里覆盖它，所以先删除
rm -f "$INSTALLER_SCRIPT"
# 这个文件只有几 KB。不设时限的话，连不上时 curl 要等几分钟，期间没有任何输出，看起来像卡死了
if curl -fsSL --max-time 30 "$DMS_URL" -o "$INSTALLER_SCRIPT"; then
    chmod +x "$INSTALLER_SCRIPT"
    chown "$TARGET_USER" "$INSTALLER_SCRIPT"
    
    # 改名之前的 AUR 包与 dux-shell 冲突，duxinstall 不会替换它们，每次都装不完，所以先在一次事务里换掉
    if pacman -Q dms-shell-git &>/dev/null || pacman -Q dms-shell-bin &>/dev/null; then
        log "Replacing the old DMS package with dux-shell..."
        if ! exe pacman -S --noconfirm --ask 4 dux-shell; then
            error "Failed to replace the old DMS package. The reason is in the pacman message above."
            exit 1
        fi
    fi

    # duxinstall 没有替换快捷键文件的参数，已有的会原样保留，例如 Shorin DMS Niri 的，所以装完后另外替换
    HAD_BINDS="false"
    if [[ -s "$HOME_DIR/.config/niri/dms/binds.kdl" ]]; then
        HAD_BINDS="true"
    fi

    log "Executing DMS installer as user ($TARGET_USER)..."
    # 给出 --compositor 和 --term 后 duxinstall 会无人值守运行，可选组件（包括登录管理器 dux-greeter）默认不安装。
    # 已有的 niri、kitty 配置默认会被保留，这样装完没有 DMS 的快捷键，所以用 --replace-configs 换成 DMS 的配置。
    if as_user bash -c "cd ~ && $INSTALLER_SCRIPT --compositor niri --term kitty --replace-configs niri,kitty --yes" \
        && command -v dms &>/dev/null && command -v niri &>/dev/null; then
        success "DMS installed successfully."
        # 放在安装成功之后，这样安装失败时，用户原来的桌面不受影响
        disable_panel_services
        # --skip-existing：niri 和 kitty 的配置刚刚装好，这里只换快捷键。原来的快捷键由 dms 备份，并显示位置。
        if [[ "$HAD_BINDS" == "true" ]] &&
            ! exe as_user dms setup headless --compositor niri --terminal kitty --skip-existing --stock-binds; then
            warn "Your previous keybinds are still in use. To switch to the DMS ones, run: dms setup headless --compositor niri --terminal kitty --skip-existing --stock-binds"
        fi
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

DMS_NIRI_CONFIG_FILE="$HOME_DIR/.config/niri/config.kdl"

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
        sed -i '/^[[:space:]]*environment[[:space:]]*{/a \    LC_CTYPE "en_US.UTF-8"\n    XMODIFIERS "@im=fcitx"\n    QT_IM_MODULES "wayland;fcitx"\n    QT_IM_MODULE "fcitx"\n    SDL_IM_MODULE "fcitx"\n    LANGUAGE "zh_CN.UTF-8"\n    LANG "zh_CN.UTF-8"' "$DMS_NIRI_CONFIG_FILE"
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

# niri's environment block only reaches programs niri starts itself. Programs started by D-Bus or systemd, such as
# the file chooser and the screen sharing dialog, would keep the system language, so pass the language on to them.
if ! grep -q "dbus-update-activation-environment" "$DMS_NIRI_CONFIG_FILE"; then
    echo 'spawn-at-startup "dbus-update-activation-environment" "--systemd" "LANG" "LANGUAGE" "LC_CTYPE"' >> "$DMS_NIRI_CONFIG_FILE"
fi

chown -R "$TARGET_USER:" "$PARENT_DIR/quickshell-dotfiles"

force_copy "$PARENT_DIR/quickshell-dotfiles/." "$HOME_DIR/"

# ==============================================================================
# filemanager
# ==============================================================================
section "Config" "file manager"

log "Configuring nautilus"
install_desktop_pkgs nautilus gnome-keyring xdg-terminal-exec
# 缩略图、压缩包、Windows 共享文件夹和右键菜单里的「在终端中打开」，没有也不影响使用桌面
install_optional_pkgs ffmpegthumbnailer gst-plugins-base gst-plugins-good gst-libav icoextract python-pillow \
    file-roller gvfs-smb nautilus-open-any-terminal
# 默认终端处理
if ! grep -qs "kitty" "$HOME_DIR/.config/xdg-terminals.list"; then
    echo 'kitty.desktop' | as_user tee -a "$HOME_DIR/.config/xdg-terminals.list" >/dev/null
fi

# if [ ! -f /usr/local/bin/gnome-terminal ] || [ -L /usr/local/bin/gnome-terminal ]; then
#   exe ln -sf /usr/bin/kitty /usr/local/bin/gnome-terminal
# fi
if pacman -T nautilus-open-any-terminal >/dev/null; then
    sudo -u "$TARGET_USER" dbus-run-session gsettings set com.github.stunkymonkey.nautilus-open-any-terminal terminal kitty
fi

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

install_desktop_pkgs xdg-desktop-portal-gnome

# ==============================================================================
#  Dispaly Manager
# ==============================================================================
section "Config" "Dispaly Manager"

if [ "$SKIP_DM" = true ]; then
    log "Display Manager setup skipped (Conflict found or user opted out)."
else
    setup_ly niri
fi


log "Module 04c completed."
