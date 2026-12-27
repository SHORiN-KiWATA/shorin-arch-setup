#!/usr/bin/env bash

# =======================================================================
# Initialization & Utilities
# =======================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PARENT_DIR="$(dirname "$SCRIPT_DIR")"

if [[ -f "$SCRIPT_DIR/00-utils.sh" ]]; then
    source "$SCRIPT_DIR/00-utils.sh"
else
    echo "Error: 00-utils.sh not found in $SCRIPT_DIR."
    exit 1
fi

check_root

# 初始化安装验证文件
rm -f "$VERIFY_LIST"

# =======================================================================
# Identify User & DM Check
# =======================================================================

log "Identifying target user..."
detect_target_user

if [[ -z "$TARGET_USER" || ! -d "$HOME_DIR" ]]; then
    error "Target user invalid or home directory does not exist."
    exit 1
fi

info_kv "Target User" "$TARGET_USER"
check_dm_conflict

# =======================================================================
# Temporary Sudo Privileges
# =======================================================================

log "Granting temporary sudo privileges..."
grant_temp_sudo

# =======================================================================
# Execution Phase
# =======================================================================

# --- 1. Dotfiles ---
section "Minimal Niri" "Dotfiles"
force_copy "$PARENT_DIR/minimal-niri-dotfiles/." "$HOME_DIR" || exit 1

# --- 2. Bookmarks ---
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

# --- 3. Niri output.kdl ---
OUTPUT_KDL="$HOME_DIR/.config/niri/output.kdl"
if [[ "$TARGET_USER" != "shorin" ]]; then
    as_user touch "$OUTPUT_KDL"
else
    as_user cp "$PARENT_DIR/minimal-niri-dotfiles/.config/niri/output-example.kdl" "$OUTPUT_KDL"
fi

# --- 4. Core Components ---
section "Minimal Niri" "Core Components"
NIRI_PKGS=(niri xwayland-satellite xdg-desktop-portal-gnome fuzzel waybar polkit-gnome mako qt5-wayland qt6-wayland brightnessctl xorg-xhost wlsunset)
install_desktop_pkgs "${NIRI_PKGS[@]}"

# --- 5. Terminal ---
section "Minimal Niri" "Terminal"
TERMINAL_PKGS=(fish foot ttf-googlesanscode-nerd ttf-maplemono-nf-cn starship eza zoxide imagemagick jq bat yazi)
install_desktop_pkgs "${TERMINAL_PKGS[@]}"

# --- 6. File Manager ---
section "Minimal Niri" "File Manager"
FM_PKGS1=(ffmpegthumbnailer gvfs-smb file-roller gnome-keyring gst-plugins-base gst-plugins-good gst-libav nautilus icoextract python-pillow)
FM_PKGS2=(xdg-desktop-portal-gtk thunar tumbler poppler-glib thunar-archive-plugin thunar-volman gvfs-mtp gvfs-gphoto2 webp-pixbuf-loader libgsf)
install_desktop_pkgs "${FM_PKGS1[@]}"
install_desktop_pkgs "${FM_PKGS2[@]}"
install_thunar_actions

install_desktop_pkgs xdg-terminal-exec

# 修复：如果不包含 foot，则追加
XDG_TERMS_LIST="$HOME_DIR/.config/xdg-terminals.list"
if ! grep -qs "foot" "$XDG_TERMS_LIST"; then
    # 确保目录存在
    mkdir -p "$(dirname "$XDG_TERMS_LIST")"
    echo 'foot.desktop' >> "$XDG_TERMS_LIST"
    chown "$TARGET_USER:" "$XDG_TERMS_LIST" 2>/dev/null || true
fi

# Nautilus 右键菜单里的「在此处打开终端」，没有也不影响使用
install_optional_pkgs nautilus-open-any-terminal
if pacman -T nautilus-open-any-terminal >/dev/null; then
    as_user dbus-run-session gsettings set com.github.stunkymonkey.nautilus-open-any-terminal terminal foot
fi
configure_nautilus_user

# --- 7. Tools ---
section "Minimal Niri" "Tools"
TOOLS_PKGS=(imv cliphist wl-clipboard shorin-contrib-git hyprlock breeze-cursors nwg-look adw-gtk-theme pavucontrol pulsemixer satty)
install_desktop_pkgs "${TOOLS_PKGS[@]}"
# 没有也不影响使用桌面，装不上只警告
OPTIONAL_PKGS=(cliphist-tui-git linuxqq-wayland-fix opencode shorin-proton-wrapper-git)
install_optional_pkgs "${OPTIONAL_PKGS[@]}"
configure_firefox_middle_click

# --- GTK 主题 ---
# 用户自己设置过主题时不改。Thunar 的样式用到 adw-gtk3 才有的颜色，在其他主题下侧栏会看不清，所以只给 adw-gtk3 用
if [[ -z "$(as_user dconf read /org/gnome/desktop/interface/gtk-theme)$(as_user dconf read /org/gnome/desktop/interface/color-scheme)" ]]; then
    as_user dbus-run-session gsettings set org.gnome.desktop.interface gtk-theme adw-gtk3-dark
    as_user dbus-run-session gsettings set org.gnome.desktop.interface color-scheme prefer-dark
fi
CURRENT_GTK_THEME=$(as_user dconf read /org/gnome/desktop/interface/gtk-theme)
GTK_CSS="$HOME_DIR/.config/gtk-3.0/gtk.css"
if [[ "$CURRENT_GTK_THEME" == *adw-gtk3* ]]; then
    force_copy "$PARENT_DIR/resources/minimal-gtk-3.0/." "$HOME_DIR/.config/gtk-3.0"
elif cmp -s "$PARENT_DIR/resources/minimal-gtk-3.0/gtk.css" "$GTK_CSS"; then
    # 以前部署的，用户后来换了主题。内容改过的不动
    log "Removing the Thunar style, because it only works with the adw-gtk3 theme."
    exe as_user rm -f "$GTK_CSS"
fi

disable_panel_services

as_user shorin link || exit 1

# --- 8. Flatpak Overrides ---
if command -v flatpak &>/dev/null; then
    section "Minimal Niri" "Flatpak Config"
    as_user flatpak override --user --filesystem=xdg-data/themes
    as_user flatpak override --user --filesystem="$HOME_DIR/.themes"
    as_user flatpak override --user --filesystem=xdg-config/gtk-4.0
    as_user flatpak override --user --filesystem=xdg-config/gtk-3.0
    # 用户换过主题时不改
    if [[ "$CURRENT_GTK_THEME" == "'adw-gtk3-dark'" ]]; then
        as_user flatpak override --user --env=GTK_THEME=adw-gtk3-dark
    fi
    as_user flatpak override --user --filesystem=xdg-config/fontconfig
fi
run_hide_desktop_file

force_copy "$PARENT_DIR/resources/Minimal-Niri使用方法.txt" "$HOME_DIR"

section "Final" "Cleanup & Boot Configuration"


if [ "$SKIP_DM" = true ]; then
    log "Display Manager setup skipped (Conflict found or user opted out)."
else
    setup_ly
fi
