#!/usr/bin/env bash

# --- Import Utilities ---
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PARENT_DIR="$(dirname "$SCRIPT_DIR")"

if [[ -f "$SCRIPT_DIR/00-utils.sh" ]]; then
    source "$SCRIPT_DIR/00-utils.sh"
else
    echo "Error: 00-utils.sh not found in $SCRIPT_DIR."
    exit 1
fi

check_root
rm -f "$VERIFY_LIST" # 确保每次运行生成全新的订单

# --- Identify User & DM Check ---
log "Identifying target user..."
detect_target_user

if [[ -z "$TARGET_USER" || ! -d "$HOME_DIR" ]]; then
    error "Target user invalid or home directory does not exist."
    exit 1
fi

info_kv "Target User" "$TARGET_USER"

check_dm_conflict

grant_temp_sudo

# --- Installation: Core Components ---
section "Shorin Noctalia" "Core Components"
log "Installing core shell components..."

install_desktop_pkgs noctalia niri xwayland-satellite kitty xdg-desktop-portal-gnome niri-sidebar-git satty mpv \
    polkit-gnome qt5-wayland qt6-wayland xorg-xhost sound-theme-freedesktop

# 放在核心包安装成功之后，这样安装失败时，用户原来的桌面不受影响
disable_panel_services

# --- Dotfiles & Wallpapers ---
section "Shorin Noctalia" "Dotfiles & Wallpapers"
log "Deploying user dotfiles..."
force_copy "$PARENT_DIR/noctalia-dotfiles/." "$HOME_DIR"

log "Deploying wallpapers..."
force_copy "$PARENT_DIR/resources/Wallpapers/." "$HOME_DIR/Pictures/Wallpapers"


# --- File Manager & Terminal Setup ---
section "Shorin Noctalia" "File Manager & Terminal"
log "Installing Nautilus, Thunar and dependencies..."
install_desktop_pkgs nautilus nautilus-open-any-terminal thunar thunar-archive-plugin thunar-volman xdg-desktop-portal-gtk \
    gvfs-smb gvfs-mtp gvfs-gphoto2 file-roller gnome-keyring gst-plugins-base gst-plugins-good gst-libav \
    tumbler ffmpegthumbnailer poppler-glib webp-pixbuf-loader libgsf icoextract python-pillow
# Thunar 右键菜单里的「粘贴为链接」「粘贴图片」「在此处打开 VSCode」由它提供
install_optional_pkgs thunar-smart-actions-git
# 创建模板文件
as_user mkdir -p "$HOME_DIR/Templates"
as_user touch "$HOME_DIR/Templates/new"
# 只在不存在时创建，重复运行时不改动用户的模板
if [ ! -e "$HOME_DIR/Templates/new.sh" ]; then
    echo '#!/usr/bin/env bash' | as_user tee "$HOME_DIR/Templates/new.sh" >/dev/null
fi
# Nautilus 配置
log "Applying Nautilus bugfixes and bookmarks..."
configure_nautilus_user
# 文件管理器侧边栏的书签，只在不存在时创建，重复运行时不改动用户自己的
BOOKMARKS_FILE="$HOME_DIR/.config/gtk-3.0/bookmarks"
if [[ ! -e "$BOOKMARKS_FILE" ]]; then
    {
        for name in DOCUMENTS PICTURES VIDEOS MUSIC DOWNLOAD; do
            # 没有设置的文件夹，得到的是家目录
            dir=$(as_user xdg-user-dir "$name")
            dir="${dir%/}"
            [[ -d "$dir" && "$dir" != "$HOME_DIR" ]] || continue
            # 书签里的地址要转义，例如空格写成 %20
            uri=$(as_user env LC_ALL=C gio info -a standard::name "$dir" | sed -n 's/^uri: //p')
            echo "$uri ${dir##*/}"
        done
        echo "file://$HOME_DIR/.config .config"
        echo "file://$HOME_DIR/.local"
    } | as_user tee "$BOOKMARKS_FILE" >/dev/null
fi
as_user sed -i "s#/home/shorin#$HOME_DIR#g" "$HOME_DIR/.config/xfce4/xfconf/xfce-perchannel-xml/thunar.xml"


# --- Terminal Utilities ---
section "Shorin Noctalia" "Terminal Utilities"
log "Installing terminal utilities..."
install_desktop_pkgs xdg-terminal-exec fish starship zoxide eza bat yazi cava imv fuzzel libnotify wl-clipboard \
    ttf-googlesanscode-nerd ttf-maplemono-nf-cn jq imagemagick slurp gpu-screen-recorder shorin-screenrec-menu-git \
    shorin-contrib-git
# timg 是终端图片预览，nwg-look 设置 GTK 外观，wf-recorder 和 wl-screenrec-git 是录屏菜单的备用后端
install_optional_pkgs shorin-proton-wrapper-git litemiyu-bin opencode linuxqq-wayland-fix \
    timg nwg-look wf-recorder wl-screenrec-git

# shorin-contrib
log "Linking shorin-contrib..."
as_user shorin link || exit 1
if command -v litemiyu &>/dev/null; then
    as_user litemiyu shellhook install --shell fish --replace
fi
# 默认终端处理
log "Configuring default terminal..."
sudo -u "$TARGET_USER" dbus-run-session gsettings set com.github.stunkymonkey.nautilus-open-any-terminal terminal kitty
# xterm链接
if command -v kitty &>/dev/null; then
    exe ln -sf /usr/bin/kitty /usr/local/bin/xterm
fi

# --- Flatpak & Theme Integration ---
section "Shorin Noctalia" "Flatpak & Theme Integration"

if command -v flatpak &>/dev/null; then
    log "Configuring Flatpak overrides and themes..."
    install_optional_pkgs bazaar
    as_user flatpak override --user --filesystem=xdg-data/themes
    as_user flatpak override --user --filesystem="$HOME_DIR/.themes"
    as_user flatpak override --user --filesystem=xdg-config/gtk-4.0
    as_user flatpak override --user --filesystem=xdg-config/gtk-3.0
    as_user flatpak override --user --env=GTK_THEME=adw-gtk3-dark
    as_user flatpak override --user --filesystem=xdg-config/fontconfig
    as_user ln -sfn /usr/share/themes "$HOME_DIR/.local/share/themes"
fi

# === Theme Components & Browser ===
log "Installing theme components and browser..."
install_desktop_pkgs adw-gtk-theme firefox breeze-cursors

# 配置 Firefox Pywalfox 与 uBlock Origin 插件安装政策
log "Configuring Firefox extensions policy..."
POL_DIR="/etc/firefox/policies"
if [ ! -e "$POL_DIR/policies.json" ]; then
    exe mkdir -p "$POL_DIR"
    cat << 'EOF' > "$POL_DIR/policies.json"
{
  "policies": {
    "Extensions": {
      "Install": [
        "https://addons.mozilla.org/firefox/downloads/latest/pywalfox/latest.xpi",
        "https://addons.mozilla.org/firefox/downloads/latest/ublock-origin/latest.xpi"
      ]
    }
  }
}
EOF
    exe chmod 755 "$POL_DIR"
    exe chmod 644 "$POL_DIR/policies.json"
elif grep -q pywalfox "$POL_DIR/policies.json"; then
    log "$POL_DIR/policies.json already exists, leaving it unchanged."
else
    warn "$POL_DIR/policies.json already exists, leaving it unchanged. To sync Firefox colors, install the Pywalfox extension in Firefox."
fi


# --- Desktop Cleanup & Tutorials ---
section "Config" "Desktop Cleanup"
log "Hiding unnecessary .desktop icons..."
run_hide_desktop_file
log "Copying tutorial files..."
force_copy "$PARENT_DIR/resources/必看-Shorin-Noctalia-Niri使用方法.txt" "$HOME_DIR"

# --- Finalization & Auto-Login ---
section "Final" "Auto-Login & Cleanup"


# --- display manager setup ---
if [ "$SKIP_DM" = true ]; then
    log "Display Manager setup skipped (Conflict found or user opted out)."
else
    
    setup_ly niri
fi

