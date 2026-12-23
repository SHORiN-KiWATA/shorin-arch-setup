#!/bin/bash
# 04e-illogical-impulse-end4-quickshell.sh

# 1. 引用工具库
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PARENT_DIR="$(dirname "$SCRIPT_DIR")"
if [ -f "$SCRIPT_DIR/00-utils.sh" ]; then
    source "$SCRIPT_DIR/00-utils.sh"
else
    echo "Error: 00-utils.sh not found."
    exit 1
fi
log "installing Illogical Impulse End4 (Quickshell)..."

VERIFY_LIST="/tmp/shorin_install_verify.list"
# 上游安装器允许忽略失败的步骤，所以由 05-verify 再确认桌面的核心确实装上了
echo "hyprland quickshell" > "$VERIFY_LIST"

# ==============================================================================
#  Identify User & DM Check
# ==============================================================================
log "Identifying user..."
detect_target_user
info_kv "Target" "$TARGET_USER"

# --- Temporary Sudo Privileges ---
log "Granting temporary sudo privileges..."
SUDO_TEMP_FILE="/etc/sudoers.d/99_shorin_installer_temp"
# 上游用 yay --sudoloop，它会反复运行 sudo -v。sudo -v 默认要求用户的所有 sudo 规则都免密，
# 而 wheel 组的规则需要密码，所以这里放宽成有一条免密规则即可，否则安装会停在密码提示上。
cat > "$SUDO_TEMP_FILE" <<EOT
$TARGET_USER ALL=(ALL) NOPASSWD: ALL
Defaults:$TARGET_USER verifypw=any
EOT
chmod 440 "$SUDO_TEMP_FILE"

cleanup_sudo() {
    if [[ -f "$SUDO_TEMP_FILE" ]]; then
        rm -f "$SUDO_TEMP_FILE"
        log "Security: Temporary sudo privileges revoked."
    fi
}
trap cleanup_sudo EXIT

# DM Check
check_dm_conflict

log "Target user for End4 installation: $TARGET_USER"
# ==============================================================================
#  install
# ==============================================================================
section "Desktop" "illogical-impulse"
# 下载并执行安装脚本
INSTALLER_SCRIPT="/tmp/end4_install.sh"
II_URL="https://ii.clsty.link/get"

log "Downloading Illogical Impulse installer wrapper..."
# 上次中断留下的文件属于目标用户，fs.protected_regular 不允许 root 在 /tmp 里覆盖它，所以先删除
rm -f "$INSTALLER_SCRIPT"
if curl -fsSL "$II_URL" -o "$INSTALLER_SCRIPT"; then
    
    chmod +x "$INSTALLER_SCRIPT"
    chown "$TARGET_USER" "$INSTALLER_SCRIPT"
    
    log "Executing End4 installer as user ($TARGET_USER)..."
    log "NOTE: The installer runs unattended. If a step fails, it asks whether to retry (Enter) or exit (e)."
    
    # 上游要用 gsettings 写字体和深色模式，还要启用 ydotool 用户服务，都需要目标用户的会话总线。
    # 从 root 运行时没有这条总线，gsettings 只打印警告就结束，设置不会保存，所以先启动目标用户的 systemd 实例。
    TARGET_UID=$(id -u "$TARGET_USER")
    exe systemctl start "user@$TARGET_UID.service"
    
    # -- 后面是传给上游 ./setup install 的参数：
    #   --force           不逐条询问；第一次安装时会把冲突的配置备份到 ~/ii-original-dots-backup
    #   --skip-sysupdate  跳过 pacman -Syu（它没有 --noconfirm），install.sh 开头已经更新过系统
    #   --skip-plasmaintg 不装 plasma-browser-integration；上游询问时默认不装，--force 却会装上
    as_user env XDG_RUNTIME_DIR="/run/user/$TARGET_UID" \
        DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$TARGET_UID/bus" \
        bash -c "cd ~ && $INSTALLER_SCRIPT -- --force --skip-sysupdate --skip-plasmaintg"
    INSTALLER_STATUS=$?
    rm -f "$INSTALLER_SCRIPT"
    
    if [ "$INSTALLER_STATUS" -eq 0 ]; then
        success "Illogical Impulse End4 installed successfully."
    else
        # 不能继续：后面会启用登录管理器并把本模块记为完成，用户重启后没有桌面，重新运行也会跳过这里
        error "End4 installation failed. Run the installer again to retry."
        exit 1
    fi
else
    error "Failed to download installer script from $II_URL."
    exit 1
fi

# ==============================================================================
#  language & input method
# ==============================================================================
section "Config" "language & input method"

IM_PKGS="rime-wanxiang-gram-zh-hans"
echo "$IM_PKGS" >> "$VERIFY_LIST"
exe as_user yay -S --noconfirm --needed --answerdiff=None --answerclean=None $IM_PKGS

# 用户已经配置过 fcitx5 时不覆盖
if [ ! -f "$HOME_DIR/.config/fcitx5/profile" ]; then
    chown -R "$TARGET_USER:" "$PARENT_DIR/quickshell-dotfiles"
    force_copy "$PARENT_DIR/quickshell-dotfiles/." "$HOME_DIR/"
fi

# custom 目录是上游留给用户的，更新时不会覆盖。Hyprland 不处理 XDG 自启动，所以在这里启动 fcitx5。
HYPR_CUSTOM_EXECS="$HOME_DIR/.config/hypr/custom/execs.lua"
if ! grep -qs "fcitx5" "$HYPR_CUSTOM_EXECS"; then
    log "Writing language and fcitx5 settings to $HYPR_CUSTOM_EXECS..."
    # 从面板启动的程序继承 Hyprland 的环境变量。文件选择窗口等由 D-Bus 或 systemd 启动的程序不继承，
    # 语言变量的第三个参数 true 让 Hyprland 也交给它们。
    as_user tee -a "$HYPR_CUSTOM_EXECS" >/dev/null <<'EOT'

-- 语言
hl.env("LANG", "zh_CN.UTF-8", true)
hl.env("LANGUAGE", "zh_CN:en", true)

-- fcitx5
hl.env("XMODIFIERS", "@im=fcitx")
hl.env("QT_IM_MODULES", "wayland;fcitx")
hl.env("QT_IM_MODULE", "fcitx")
hl.env("SDL_IM_MODULE", "fcitx")
hl.on("hyprland.start", function()
    hl.exec_cmd("fcitx5 -d")
end)
EOT
fi

# === 隐藏多余的 Desktop 图标 ===
section "Config" "Hiding useless .desktop files"
log "Hiding useless .desktop files"
run_hide_desktop_file

# ==============================================================================
#  autologin
# ==============================================================================
section "Config" "Display Manager"

if [ "$SKIP_DM" = true ]; then
    log "Display Manager setup skipped (Conflict found or user opted out)."
    warn "You will need to start your session manually from the TTY."
else
    
    setup_ly
fi

log "Module 04e (End4) completed."
