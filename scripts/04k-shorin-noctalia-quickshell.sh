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

# --- Dotfiles & Wallpapers ---
section "Shorin Noctalia" "Dotfiles & Wallpapers"
log "Deploying user dotfiles..."
DOTFILES_SRC="$PARENT_DIR/noctalia-dotfiles"
chown -R "$TARGET_USER:" "$DOTFILES_SRC"
force_copy "$DOTFILES_SRC/." "$HOME_DIR"

log "Deploying wallpapers..."
WALLPAPER_SOURCE_DIR="$PARENT_DIR/resources/Wallpapers"
WALLPAPER_DIR="$HOME_DIR/Pictures/Wallpapers"
chown -R "$TARGET_USER:" "$WALLPAPER_SOURCE_DIR"
as_user mkdir -p "$WALLPAPER_DIR"
force_copy "$WALLPAPER_SOURCE_DIR/." "$WALLPAPER_DIR/"


# --- File Manager & Terminal Setup ---
section "Shorin Noctalia" "File Manager & Terminal"
log "Installing Nautilus, Thunar and dependencies..."
install_desktop_pkgs nautilus nautilus-open-any-terminal thunar thunar-archive-plugin thunar-volman xdg-desktop-portal-gtk \
    gvfs-smb gvfs-mtp gvfs-gphoto2 file-roller gnome-keyring gst-plugins-base gst-plugins-good gst-libav \
    tumbler ffmpegthumbnailer poppler-glib webp-pixbuf-loader libgsf icoextract python-pillow
# 创建模板文件
as_user mkdir -p "$HOME_DIR/Templates"
as_user touch "$HOME_DIR/Templates/new" "$HOME_DIR/Templates/new.sh"
if ! grep -q '^#!' "$HOME_DIR/Templates/new.sh"; then
    as_user bash -c "echo '#!/usr/bin/env bash' >> '$HOME_DIR/Templates/new.sh'"
fi
chown -R "$TARGET_USER:" "$HOME_DIR/Templates"
# Nautilus 配置
log "Applying Nautilus bugfixes and bookmarks..."
configure_nautilus_user
# bookmarks修复
as_user sed -i "s/shorin/$TARGET_USER/g" "$HOME_DIR/.config/gtk-3.0/bookmarks"


# --- Terminal Utilities ---
section "Shorin Noctalia" "Terminal Utilities"
log "Installing terminal utilities..."
TERM_PKGS=(xdg-terminal-exec bat fuzzel shorin-screenrec-menu-git gpu-screen-recorder ttf-googlesanscode-nerd ttf-maplemono-nf-cn eza zoxide starship jq fish libnotify imv cava yazi litemiyu-bin imagemagick wl-clipboard shorin-contrib-git shorin-proton-wrapper-git slurp opencode rime-wanxiang-gram-zh-hans)
# 已经装了 AUR 正式版 linuxqq-wayland-fix 时不再装 -git，两个包互相冲突
pacman -T linuxqq-wayland-fix >/dev/null || TERM_PKGS+=(linuxqq-wayland-fix-git)
install_desktop_pkgs "${TERM_PKGS[@]}"

# 可有可无的软件，装不上时只警告：终端图片预览、GTK 外观设置、录屏菜单的两个备用后端
mapfile -t OPTIONAL_PKGS < <(pacman -T timg nwg-look wf-recorder wl-screenrec-git)
if [ ${#OPTIONAL_PKGS[@]} -gt 0 ] &&
    ! exe as_user yay -S --noconfirm --needed --answerdiff=None --answerclean=None "${OPTIONAL_PKGS[@]}"; then
    warn "Some optional packages could not be installed: ${OPTIONAL_PKGS[*]}"
fi

# shorin-contrib
log "Linking shorin-contrib..."
as_user shorin link
as_user litemiyu shellhook install --shell fish --replace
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
    install_desktop_pkgs bazaar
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
    warn "You will need to start your session manually from the TTY."
else
    
    setup_ly
fi

