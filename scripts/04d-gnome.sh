#!/bin/bash

# ==============================================================================
# GNOME Setup Script (04d-gnome.sh) - Fixed D-Bus & Extensions & Verify & DMCheck
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PARENT_DIR="$(dirname "$SCRIPT_DIR")"

# 检查 utils 脚本
if [ -f "$SCRIPT_DIR/00-utils.sh" ]; then
    source "$SCRIPT_DIR/00-utils.sh"
else
    echo "Error: 00-utils.sh not found."
    exit 1
fi

log "Initializing installation..."

check_root

# 初始化 Verify 列表
VERIFY_LIST="/tmp/shorin_install_verify.list"
rm -f "$VERIFY_LIST"

# ==============================================================================
#  Identify User & DM Check
# ==============================================================================
detect_target_user
TARGET_UID=$(id -u "$TARGET_USER")

info_kv "Target User" "$TARGET_USER"
info_kv "Home Dir"    "$HOME_DIR"

# 调用 Utils 函数进行冲突检测 (会自动设置 $SKIP_DM 变量)
check_dm_conflict

# ==================================
# temp sudo without passwd
# ==================================
SUDO_TEMP_FILE="/etc/sudoers.d/99_shorin_installer_temp"
echo "$TARGET_USER ALL=(ALL) NOPASSWD: ALL" >"$SUDO_TEMP_FILE"
chmod 440 "$SUDO_TEMP_FILE"
log "Temp sudo file created..."

cleanup_sudo() {
    if [ -f "$SUDO_TEMP_FILE" ]; then
        rm -f "$SUDO_TEMP_FILE"
        log "Security: Temporary sudo privileges revoked."
    fi
}

trap cleanup_sudo EXIT

# 记入 Verify 列表并安装。失败就停止，重新运行 install.sh 时会再执行一遍本模块
install_pkgs() {
    echo "$*" >> "$VERIFY_LIST"
    if ! exe as_user yay -S --noconfirm --needed --answerdiff=None --answerclean=None "$@"; then
        error "Package installation failed. Fix the problem above, then run the installer again."
        exit 1
    fi
}

#=================================================
# Step 1: Install base pkgs
#=================================================
section "Step 1" "Install base pkgs"
log "Installing GNOME and base tools..."

GNOME_BASE_PKGS="gnome-shell gnome-backgrounds gnome-tweaks gdm ghostty celluloid loupe gnome-control-center bazaar flatpak file-roller nautilus-python qt5-wayland qt6-wayland firefox nm-connection-editor pacman-contrib dnsmasq ttf-googlesanscode-nerd"
install_pkgs $GNOME_BASE_PKGS

# Enable Display Manager (GDM)
if [ "$SKIP_DM" = true ]; then
    log "Display Manager setup skipped (Conflict found or user opted out)."
else
    log "Enabling GDM..."
    # --force：走到这里说明没有启用其他登录管理器，只会换掉卸载它们之后留下的失效链接
    if ! exe systemctl enable --force gdm.service; then
        error "GDM could not be enabled, so there would be no login screen after a reboot. Fix the problem above, then run the installer again."
        exit 1
    fi
    success "GDM enabled."
fi

GNOME_FM_PKGS="ffmpegthumbnailer gvfs-smb nautilus-open-any-terminal file-roller gnome-keyring gst-plugins-base gst-plugins-good gst-libav nautilus icoextract python-pillow"
install_pkgs $GNOME_FM_PKGS

# 快捷键 Super+Shift+S（截图编辑）和 Super+`（任务管理器）调用的程序。
# 指定 tesseract-data-eng：gradia 默认用英文识别文字，不指定的话会装上按字母排第一的南非语
GNOME_SHORTCUT_PKGS="gradia tesseract-data-eng mission-center"
install_pkgs $GNOME_SHORTCUT_PKGS

log "Packages installed successfully."

#=================================================
# Step 2: Set default terminal (修复：加入 D-Bus)
#=================================================
section "Step 2" "Set default terminal"
log "Setting GNOME default terminal to Ghostty..."

# 使用 sudo -u 切换用户，并启动临时 dbus-launch 以确保 gsettings 生效
sudo -u "$TARGET_USER" bash <<EOF
    # D-Bus Fix
    if [ -z "\$DBUS_SESSION_BUS_ADDRESS" ]; then
        eval \$(dbus-launch --sh-syntax)
        trap "kill \$DBUS_SESSION_BUS_PID" EXIT
    fi

    # terminal 的两个键标着已弃用，但 GNOME Shell 51 的 Alt+F2 按 Ctrl+回车“在终端里运行”仍然读取它们
    gsettings set org.gnome.desktop.default-applications.terminal exec 'ghostty'
    gsettings set org.gnome.desktop.default-applications.terminal exec-arg '-e'
    gsettings set com.github.stunkymonkey.nautilus-open-any-terminal terminal custom
    gsettings set com.github.stunkymonkey.nautilus-open-any-terminal custom-local-command 'ghostty --working-directory=%s'
    gsettings set org.gnome.settings-daemon.plugins.xsettings overrides "{'Gtk/IMModule':<'fcitx'>}"
EOF

#=================================================
# Step 3: Set locale
#=================================================
section "Step 3" "Set locale"
log "Configuring GNOME locale for user $TARGET_USER..."
ACCOUNT_FILE="/var/lib/AccountsService/users/$TARGET_USER"
ACCOUNT_DIR=$(dirname "$ACCOUNT_FILE")
mkdir -p "$ACCOUNT_DIR"
if grep -qs '^\[User\]' "$ACCOUNT_FILE"; then
    # 文件里还有头像、上次使用的会话等设置，只替换语言这一行
    sed -i -e '/^Languages=/d' -e '/^\[User\]/a Languages=zh_CN.UTF-8' "$ACCOUNT_FILE"
else
    cat > "$ACCOUNT_FILE" <<EOF
[User]
Languages=zh_CN.UTF-8
EOF
fi

#=================================================
# Step 4: Configure Shortcuts (修复：加入 D-Bus)
#=================================================
section "Step 4" "Configure Shortcuts"
log "Configuring shortcuts..."

sudo -u "$TARGET_USER" bash <<EOF
    # ================= D-Bus Fix =================
    # 在非图形化环境修改 dconf 必须手动启动 session bus
    if [ -z "\$DBUS_SESSION_BUS_ADDRESS" ] || [ ! -e "\${DBUS_SESSION_BUS_ADDRESS#unix:path=}" ]; then
        echo "   -> Starting temporary D-Bus session for shortcuts..."
        eval \$(dbus-launch --sh-syntax)
        trap "kill \$DBUS_SESSION_BUS_PID" EXIT
    fi
    # =============================================

    echo "   ➜ Applying shortcuts for user: $TARGET_USER..."

    # 1. 窗口管理
    SCHEMA="org.gnome.desktop.wm.keybindings"
    gsettings set \$SCHEMA close "['<Super>q']"
    gsettings set \$SCHEMA show-desktop "['<Super>h']"
    gsettings set \$SCHEMA toggle-fullscreen "['<Alt><Super>f']"
    gsettings set \$SCHEMA toggle-maximized "['<Super>f']"

    gsettings set \$SCHEMA maximize "[]"
    gsettings set \$SCHEMA minimize "[]"
    gsettings set \$SCHEMA unmaximize "[]"

    gsettings set \$SCHEMA switch-to-workspace-left "['<Shift><Super>q']"
    gsettings set \$SCHEMA switch-to-workspace-right "['<Shift><Super>e']"
    gsettings set \$SCHEMA move-to-workspace-left "['<Control><Super>q']"
    gsettings set \$SCHEMA move-to-workspace-right "['<Control><Super>e']"

    gsettings set \$SCHEMA switch-applications "['<Alt>Tab']"
    gsettings set \$SCHEMA switch-applications-backward "['<Shift><Alt>Tab']"
    gsettings set \$SCHEMA switch-group "['<Alt>grave']"
    gsettings set \$SCHEMA switch-group-backward "['<Shift><Alt>grave']"

    gsettings set \$SCHEMA switch-input-source "[]"
    gsettings set \$SCHEMA switch-input-source-backward "[]"

    # Super+右键拖动调整窗口大小
    gsettings set org.gnome.desktop.wm.preferences resize-with-right-button true

    # 2. Shell 全局
    SCHEMA="org.gnome.shell.keybindings"
    gsettings set \$SCHEMA screenshot "['<Shift><Control><Super>a']"
    gsettings set \$SCHEMA screenshot-window "['<Control><Super>a']"
    gsettings set \$SCHEMA show-screenshot-ui "['<Alt><Super>a']"

    gsettings set \$SCHEMA toggle-application-view "['<Super>g']"
    gsettings set \$SCHEMA toggle-quick-settings "['<Control><Super>s']"
    gsettings set \$SCHEMA toggle-message-tray "[]"

    # 3. 自定义快捷键
    SCHEMA="org.gnome.settings-daemon.plugins.media-keys"
    gsettings set \$SCHEMA magnifier "['<Alt><Super>0']"
    gsettings set \$SCHEMA screenreader "[]"

    add_custom() {
        local index="\$1"
        local name="\$2"
        local cmd="\$3"
        local bind="\$4"

        local path="/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/custom\$index/"
        local key_schema="org.gnome.settings-daemon.plugins.media-keys.custom-keybinding:\$path"

        gsettings set "\$key_schema" name "\$name"
        gsettings set "\$key_schema" command "\$cmd"
        gsettings set "\$key_schema" binding "\$bind"
        echo "\$path"
    }

    # 重置列表以避免冲突
    gsettings set \$SCHEMA custom-keybindings "[]"

    P0=\$(add_custom 0 "openbrowser" "firefox" "<Super>b")
    P1=\$(add_custom 1 "openterminal" "ghostty" "<Super>t")
    P2=\$(add_custom 2 "missioncenter" "missioncenter" "<Super>grave")
    P3=\$(add_custom 3 "opennautilus" "nautilus" "<Super>e")
    P4=\$(add_custom 4 "editscreenshot" "gradia --screenshot" "<Shift><Super>s")
    P5=\$(add_custom 5 "gnome-control-center" "gnome-control-center" "<Control><Alt>s")

    CUSTOM_LIST="['\$P0', '\$P1', '\$P2', '\$P3', '\$P4', '\$P5']"
    gsettings set \$SCHEMA custom-keybindings "\$CUSTOM_LIST"

    echo "   ➜ Shortcuts synced successfully."
EOF

#=================================================
# Step 5: Extensions
#=================================================
section "Step 5" "Install Extensions"
log "Installing Extensions CLI..."

EXT_CLI_PKGS="gnome-extensions-cli ttf-googlesanscode-nerd ttf-maplemono-nf-cn rime-wanxiang-gram-zh-hans"
install_pkgs $EXT_CLI_PKGS

EXTENSION_LIST=(
    "user-theme@gnome-shell-extensions.gcampax.github.com"
    "arch-update@RaphaelRochet"
    "aztaskbar@aztaskbar.gitlab.com"
    "blur-my-shell@aunetx"
    "caffeine@patapon.info"
    "clipboard-indicator@tudmotu.com"
    "color-picker@tuberry"
    "desktop-cube@schneegans.github.com"
    "fuzzy-application-search@mkhl.codeberg.page"
    "lockkeys@vaina.lt"
    "middleclickclose@paolo.tranquilli.gmail.com"
    "steal-my-focus-window@steal-my-focus-window"
    "tilingshell@ferrarodomenico.com"
    "kimpanel@kde.org"
    "rounded-window-corners@fxgn"
    "appindicatorsupport@rgcjonas.gmail.com"
)
log "Downloading extensions..."
# --filesystem：此时没有 GNOME 会话，直接下载解压到用户目录，并编译扩展的 schema。
# 错误输出写进日志：每装一个扩展它都会提示一次无法重启 GNOME Shell。
# 它下载时没有超时，查询任何一个扩展出错就一个也不装，失败时退出码还可能是 0，
# 所以在这里限时，按文件检查结果，缺的再试，一共三次。
# --foreground：不加的话按 Ctrl+C 停不下正在进行的下载
MISSING_EXTENSIONS=("${EXTENSION_LIST[@]}")
for _ in 1 2 3; do
    as_user timeout --foreground 3m gnome-extensions-cli --filesystem install "${MISSING_EXTENSIONS[@]}" 2>>"$TEMP_LOG_FILE"
    MISSING_EXTENSIONS=()
    for ext in "${EXTENSION_LIST[@]}"; do
        [ -f "$HOME_DIR/.local/share/gnome-shell/extensions/$ext/metadata.json" ] || MISSING_EXTENSIONS+=("$ext")
    done
    [ ${#MISSING_EXTENSIONS[@]} -eq 0 ] && break
done
if [ ${#MISSING_EXTENSIONS[@]} -eq 0 ]; then
    success "All ${#EXTENSION_LIST[@]} extensions installed."
else
    warn "${#MISSING_EXTENSIONS[@]} extensions were not installed: ${MISSING_EXTENSIONS[*]}"
    warn "Install them later from https://extensions.gnome.org. After the installation, the log is in $HOME_DIR/Documents/log-shorin-arch-setup.txt."
fi

section "Step 5.2" "Enable GNOME Extensions"
# 【核心修复】：为启用扩展添加 D-Bus 支持
sudo -u "$TARGET_USER" bash -s -- "${EXTENSION_LIST[@]}" <<EOF
    # D-Bus Fix
    if [ -z "\$DBUS_SESSION_BUS_ADDRESS" ]; then
        eval \$(dbus-launch --sh-syntax)
        trap "kill \$DBUS_SESSION_BUS_PID" EXIT
    fi

    echo "   ➜ Activating extensions via gsettings (D-Bus Active)..."

    enable_extension() {
        local uuid="\$1"
        local current_list=\$(gsettings get org.gnome.shell enabled-extensions)

        if [[ "\$current_list" == *"\$uuid"* ]]; then
            echo "   -> Extension \$uuid already enabled."
        else
            echo "   -> Enabling extension: \$uuid"
            if [ "\$current_list" = "@as []" ]; then
                gsettings set org.gnome.shell enabled-extensions "['\$uuid']"
            else
                new_list="\${current_list%]}, '\$uuid']"
                gsettings set org.gnome.shell enabled-extensions "\$new_list"
            fi
        fi
    }

    for ext in "\$@"; do
        enable_extension "\$ext"
    done

    # Arch 更新扩展默认用 gnome-terminal 更新，这里没有安装它，改用 ghostty；更新完仍然等按回车再关闭。
    # 扩展的 schema 不在系统目录里，gsettings 找不到，所以用 dconf 直接写
    echo "   ➜ Setting the Arch update command to Ghostty..."
    dconf write /org/gnome/shell/extensions/arch-update/update-cmd "'ghostty -e /bin/sh -c \"sudo pacman -Syu ; echo Done - Press enter to exit; read _\"'"
EOF

#=================================================
# Firefox Policies
#=================================================
section "Firefox" "Configuring Firefox GNOME Integration"

FF_GNOME_PKGS="gnome-browser-connector"
install_pkgs $FF_GNOME_PKGS

POL_DIR="/etc/firefox/policies"
if [ -e "$POL_DIR/policies.json" ]; then
    log "$POL_DIR/policies.json already exists, leaving it unchanged."
else
    exe mkdir -p "$POL_DIR"
    echo '{
  "policies": {
    "Extensions": {
      "Install": [
        "https://addons.mozilla.org/firefox/downloads/latest/gnome-shell-integration/latest.xpi"
      ]
    }
  }
}' > "$POL_DIR/policies.json"
    exe chmod 755 "$POL_DIR" && exe chmod 644 "$POL_DIR/policies.json"
    log "Firefox policies updated."
fi

#=================================================
# Nautilus Fix
#=================================================
configure_nautilus_user


#=================================================
# Dotfiles
#=================================================
section "Dotfiles" "Deploying dotfiles"
GNOME_DOTFILES_DIR=$PARENT_DIR/gnome-dotfiles

log "Ensuring .config exists..."
sudo -u $TARGET_USER mkdir -p $HOME_DIR/.config

log "Copying dotfiles..."
if [ -d "$GNOME_DOTFILES_DIR" ]; then
    # 以用户身份复制，否则家目录里的 .vimrc 和 .gtkrc-2.0 会属于 root
    if ! force_copy "$GNOME_DOTFILES_DIR/." "$HOME_DIR"; then
        error "Failed to deploy dotfiles."
        exit 1
    fi
else
    warn "Dotfiles directory not found: $GNOME_DOTFILES_DIR"
fi

as_user mkdir -p "$HOME_DIR/Templates"
as_user touch "$HOME_DIR/Templates/new"
# 只在不存在时创建，重复运行时不清空用户改过的模板
if [ ! -e "$HOME_DIR/Templates/new.sh" ]; then
    sudo -u "$TARGET_USER" bash -c "echo '#!/usr/bin/env bash' > $HOME_DIR/Templates/new.sh"
    sudo -u "$TARGET_USER" chmod +x "$HOME_DIR/Templates/new.sh"
fi

if command -v flatpak &>/dev/null; then
    sudo -u "$TARGET_USER" flatpak override --user --filesystem=xdg-config/fontconfig
fi

log "Installing shell tools..."
SHELL_TOOLS_PKGS="starship eza fish zoxide yazi jq timg imagemagick shorin-contrib-git bat shorin-proton-wrapper-git litemiyu-bin"
install_pkgs $SHELL_TOOLS_PKGS

as_user shorin link
as_user litemiyu shellhook install --shell fish --replace



# === 隐藏多余的 Desktop 图标 ===
section "Config" "Hiding useless .desktop files"
log "Hiding useless .desktop files"
run_hide_desktop_file


log "Installation Complete! Please reboot."
cleanup_sudo