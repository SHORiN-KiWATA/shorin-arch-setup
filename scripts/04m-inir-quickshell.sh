#!/bin/bash
# 04m-inir-quickshell.sh

# 1. 引用工具库
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PARENT_DIR="$(dirname "$SCRIPT_DIR")"
if [[ -f "$SCRIPT_DIR/00-utils.sh" ]]; then
    source "$SCRIPT_DIR/00-utils.sh"
else
    echo "Error: 00-utils.sh not found in $SCRIPT_DIR."
    exit 1
fi

rm -f "$VERIFY_LIST"

log "Installing iNiR..."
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

# iNiR 的 setup 在系统没有 display-manager.service 时会启用 sddm（ly 不提供这个别名，所以装了 ly 也一样）。
# 它启用之后还可能失败或被 Ctrl+C 中断，所以在脚本退出时关闭。留着的话，重新运行时会被当成用户自己启用的。
SDDM_WAS_ENABLED="false"
if systemctl is-enabled sddm.service &>/dev/null; then
    SDDM_WAS_ENABLED="true"
fi

# 会取代 grant_temp_sudo 设置的 EXIT trap，所以撤销临时免密也写在这里
cleanup() {
    trap '' INT
    rm -f "$SUDO_TEMP_FILE"
    if [[ "$SDDM_WAS_ENABLED" == "false" ]] && systemctl is-enabled sddm.service &>/dev/null; then
        log "Disabling SDDM enabled by the iNiR installer..."
        exe systemctl disable sddm.service
    fi
    # setup 还没有写入自己的 niri 配置就停下时，把用户原来的移回去，面板也恢复成原来的。
    # setup 在写入配置之前就启用了 inir.service，留着会和原来的面板同时出现。
    # 看 setup 最后写的 90-user-extra.kdl：它先写 config.kdl，再写 config.d 里的文件，正好在中间停下时，config.kdl
    # 引用的文件还不全。也不能看目录：DMS 还在运行时，改一次布局就会重新建出它，里面只有 DMS 刚写的文件。
    # 上游以后改了这个文件名的话，没有装完时每次都会还原，原来的桌面仍然能用。装完之后 NIRI_BACKUP_DIR 会清空，不会还原。
    # -L：用户的 niri 目录可能是相对路径的软链接（例如 stow 建的），移进备份目录后指不到东西，-e 会当成不存在。
    if [[ ( -L "$NIRI_BACKUP_DIR/niri" || -e "$NIRI_BACKUP_DIR/niri" ) && ! -e "$NIRI_CONFIG_DIR/config.d/90-user-extra.kdl" ]]; then
        log "Restoring your previous niri config and panel..."
        if [[ -e "$NIRI_CONFIG_DIR" ]]; then
            exe as_user mv "$NIRI_CONFIG_DIR" "$NIRI_BACKUP_DIR/niri.new"
        fi
        exe as_user mv -T "$NIRI_BACKUP_DIR/niri" "$NIRI_CONFIG_DIR"
        rm -f "$NIRI_WANTS_DIR/inir.service"
        if [[ -n "$DMS_SERVICE" ]]; then
            exe as_user ln -sf "$DMS_SERVICE" "$NIRI_WANTS_DIR/dms.service"
        fi
    fi
}
trap cleanup EXIT

log "Target user for iNiR installation: $TARGET_USER"

# 下载并执行安装脚本
# `inir update` 从安装时用的这份 git 仓库更新，所以放在用户的家目录里，不能放在重启就清空的 /tmp。
INIR_REPO_DIR="$HOME_DIR/inir"
INIR_URL="https://github.com/snowarch/inir.git"

log "Downloading iNiR..."
if [[ -d "$INIR_REPO_DIR/.git" ]]; then
    # 上游改写过历史、仓库里有本地改动或者断网时更新不了，已有的版本仍然可以安装
    if ! exe as_user git -C "$INIR_REPO_DIR" pull --ff-only; then
        warn "Could not update $INIR_REPO_DIR. The reason is in the git message above."
        warn "Installing the iNiR version that is already there. To get the latest one, rename that directory and run the installer again."
    fi
elif ! exe as_user git -C "$HOME_DIR" clone --depth 1 "$INIR_URL" "$INIR_REPO_DIR"; then
    error "Failed to download iNiR from $INIR_URL to $INIR_REPO_DIR."
    exit 1
fi

# 从别的 niri 桌面换过来时，停用它的面板服务，并把 niri 配置整个目录移走。以前装过 iNiR 的话，setup 看到已有的
# config.kdl 就不会换成自己的，结果没有 iNiR 的快捷键；它要换的时候，又会删掉目录里的其他文件。
# 现在用的就是 iNiR 时两样都不动，这样更新失败时，原来的桌面还能用。
NIRI_CONFIG_DIR="$HOME_DIR/.config/niri"
NIRI_WANTS_DIR="$HOME_DIR/.config/systemd/user/niri.service.wants"
if ! grep -Eqs '^[[:space:]]*include[[:space:]].*90-user-extra\.kdl"' "$NIRI_CONFIG_DIR/config.kdl"; then
    DMS_SERVICE=$(readlink "$NIRI_WANTS_DIR/dms.service")
    if [[ -L "$NIRI_CONFIG_DIR" || -e "$NIRI_CONFIG_DIR" ]]; then
        NIRI_BACKUP_DIR="$HOME_DIR/shorin-backup-$(date +%Y-%m-%d_%H-%M-%S)/.config"
        if ! { as_user mkdir -p "$NIRI_BACKUP_DIR" && as_user mv "$NIRI_CONFIG_DIR" "$NIRI_BACKUP_DIR/"; }; then
            error "Failed to move $NIRI_CONFIG_DIR to $NIRI_BACKUP_DIR."
            NIRI_BACKUP_DIR=""
            exit 1
        fi
        log "Your previous niri config was moved to $NIRI_BACKUP_DIR/niri"
    fi
    # 移走之后才停用，这样移动失败时，原来的面板还在
    disable_panel_services
fi

# setup 只有连得上用户的 systemd 时才安装 inir.service，所以先启动它，并把地址传给安装器。
TARGET_UID=$(id -u "$TARGET_USER")
exe systemctl start "user@$TARGET_UID.service"

log "Executing iNiR installer as user ($TARGET_USER)..."
# --skip-sysupdate：不再运行 pacman -Syu，install.sh 开头已经更新过系统。更新内核时按 Ctrl+C，/boot 里会没有内核，重启后进不了系统。
# BOLD 和 ITALIC：setup 用 gum 显示标题和提问，gum 把这两个变量当成参数读，遇到 00-utils.sh 导出的颜色代码就报错。
if as_user env -u BOLD -u ITALIC XDG_RUNTIME_DIR="/run/user/$TARGET_UID" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$TARGET_UID/bus" \
    bash -c "cd ~ && $INIR_REPO_DIR/setup install -y --skip-sysupdate"; then
    log "iNiR installation process completed successfully."
else
    warn "iNiR installer returned an error code. You may need to install it manually."
    exit 1
fi

# ====verify =====

if ! command -v niri &>/dev/null; then
    warn "iNiR (niri) command not found after installation. Please verify manually."
    exit 1
fi

if [[ ! -e "$NIRI_WANTS_DIR/inir.service" ]]; then
    error "inir.service is not enabled for niri, so iNiR would not start after login."
    exit 1
fi

# iNiR 已经装好，后面的步骤失败时不再还原原来的桌面
NIRI_BACKUP_DIR=""

# ==============================================================================
#  autosatrt
# ==============================================================================
# 上游留给用户的 niri 配置，最后加载，iNiR 更新时不会改动它。
INIR_USER_CONFIG="$HOME_DIR/.config/niri/config.d/90-user-extra.kdl"

if ! grep -qs "+si:localuser:root" "$INIR_USER_CONFIG"; then
    log "Adding xhost to $INIR_USER_CONFIG..."
    echo 'spawn-at-startup "xhost" "+si:localuser:root"' | as_user tee -a "$INIR_USER_CONFIG" >/dev/null
fi

# iNiR 由 inir.service 启动，拿不到 niri environment 里的语言设置，这里单独设置，让面板显示中文。
as_user mkdir -p "$HOME_DIR/.config/systemd/user/inir.service.d"
as_user tee "$HOME_DIR/.config/systemd/user/inir.service.d/locale.conf" >/dev/null << EOT
[Service]
Environment=LANG=zh_CN.UTF-8 LANGUAGE=zh_CN.UTF-8
EOT

# ==============================================================================
#  fcitx5 configuration and locale
# ==============================================================================
section "Config" "input method"

# fcitx5 is started by its XDG autostart entry (org.fcitx.Fcitx5.desktop). Don't add a
# spawn-at-startup for it: a second instance racing the first leaves niri without an input method.

if grep -q 'XMODIFIERS "@im=fcitx"' "$INIR_USER_CONFIG"; then
    log "Environment variables for fcitx already exist, skipping."
elif grep -q "^[[:space:]]*environment[[:space:]]*{" "$INIR_USER_CONFIG"; then
    log "Existing environment block found. Injecting fcitx variables..."
    sed -i '/^[[:space:]]*environment[[:space:]]*{/a \    XMODIFIERS "@im=fcitx"\n    QT_IM_MODULES "wayland;fcitx"\n    QT_IM_MODULE "fcitx"\n    SDL_IM_MODULE "fcitx"\n    LANGUAGE "zh_CN.UTF-8"\n    LANG "zh_CN.UTF-8"' "$INIR_USER_CONFIG"
else
    log "Adding fcitx variables to $INIR_USER_CONFIG..."
    as_user tee -a "$INIR_USER_CONFIG" >/dev/null << EOT

environment {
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
if ! grep -q "dbus-update-activation-environment" "$INIR_USER_CONFIG"; then
    echo 'spawn-at-startup "dbus-update-activation-environment" "--systemd" "LANG" "LANGUAGE"' | as_user tee -a "$INIR_USER_CONFIG" >/dev/null
fi

chown -R "$TARGET_USER:" "$PARENT_DIR/quickshell-dotfiles"

force_copy "$PARENT_DIR/quickshell-dotfiles/." "$HOME_DIR/"

# ==============================================================================
# filemanager
# ==============================================================================
section "Config" "file manager"

install_desktop_pkgs nautilus gnome-keyring xdg-terminal-exec
# 缩略图、压缩包、Windows 共享文件夹和右键菜单里的「在终端中打开」，没有也不影响使用桌面
install_optional_pkgs ffmpegthumbnailer gst-plugins-base gst-plugins-good gst-libav icoextract python-pillow \
    file-roller gvfs-smb nautilus-open-any-terminal
# 默认终端处理
if ! grep -qs "kitty" "$HOME_DIR/.config/xdg-terminals.list"; then
    echo 'kitty.desktop' | as_user tee -a "$HOME_DIR/.config/xdg-terminals.list" >/dev/null
fi

if pacman -T nautilus-open-any-terminal >/dev/null; then
    sudo -u "$TARGET_USER" dbus-run-session gsettings set com.github.stunkymonkey.nautilus-open-any-terminal terminal kitty
fi

as_user mkdir -p "$HOME_DIR/Templates"
as_user touch "$HOME_DIR/Templates/new"
as_user touch "$HOME_DIR/Templates/new.sh"
if [[ -f "$HOME_DIR/Templates/new.sh" ]] && grep -q "#!" "$HOME_DIR/Templates/new.sh"; then
    log "Template new.sh already initialized."
else
    as_user bash -c "echo '#!/usr/bin/env bash' >> '$HOME_DIR/Templates/new.sh'"
fi
chown -R "$TARGET_USER:" "$HOME_DIR/Templates"
configure_nautilus_user

# ==============================================================================
#  screenshare
# ==============================================================================
section "Config" "screenshare"

install_desktop_pkgs xdg-desktop-portal-gnome

run_hide_desktop_file

# ==============================================================================
#  Dispaly Manager
# ==============================================================================
section "Config" "Dispaly Manager"

if [ "$SKIP_DM" = true ]; then
    log "Display Manager setup skipped (Conflict found or user opted out)."
else
    setup_ly
fi

log "Module 04m completed."