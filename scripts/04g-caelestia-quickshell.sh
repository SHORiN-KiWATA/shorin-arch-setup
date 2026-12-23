#!/bin/bash

# ==============================================================================
#  1. Load Utilities
# ==============================================================================
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PARENT_DIR="$(dirname "$SCRIPT_DIR")"

if [ -f "$SCRIPT_DIR/00-utils.sh" ]; then
    source "$SCRIPT_DIR/00-utils.sh"
else
    echo "Error: 00-utils.sh not found."
    exit 1
fi

section "Start" "Installing Caelestia (Quickshell)..."

# ==============================================================================
#  2. Identify User & Display Manager Check
# ==============================================================================
log "Identifying target user..."

# Detect user ID 1000 or prompt manually
detect_target_user

info_kv "Target User" "$TARGET_USER"
info_kv "Home Dir"    "$HOME_DIR"

check_dm_conflict

# ==============================================================================
#  3. Temporary Sudo Access
# ==============================================================================
# Grant passwordless sudo temporarily for the installer to run smoothly
grant_temp_sudo
log "Privilege escalation: Temporary passwordless sudo enabled."

# ==============================================================================
#  4. Installation (Caelestia)
# ==============================================================================
section "Install" "Running Caelestia Installer"

rm -f "$VERIFY_LIST"
echo "caelestia-shell hyprland" >> "$VERIFY_LIST"

INSTALLED_HYPRLAND=$(pacman -Qq hyprland 2>/dev/null)
if [[ -n "$INSTALLED_HYPRLAND" && "$INSTALLED_HYPRLAND" != "hyprland" ]]; then
    error "Caelestia installs hyprland, which conflicts with $INSTALLED_HYPRLAND."
    log "Run 'sudo pacman -S hyprland' and answer y to replace $INSTALLED_HYPRLAND. Then run the installer again."
    exit 1
fi

# Packages from another desktop can conflict with the ones Caelestia needs. It installs with --noconfirm and
# fails on a conflict, so replace them first. "--ask 4" agrees to that in a single transaction: if the download
# fails, the old package stays. install_desktop_pkgs would skip them, because the old one provides the same name.
# $1: name that both packages provide, $2: the new package, $3...: more options
replace_conflicting_pkg() {
    local installed new="$2"
    installed=$(pacman -Qq "$1" 2>/dev/null)
    [[ -n "$installed" && "$installed" != "$new" ]] || return 0
    log "Replacing $installed with $new..."
    if ! exe as_user yay -S --noconfirm --ask 4 --needed --answerdiff=None --answerclean=None "${@:3}" "$new"; then
        error "Failed to replace $installed with $new."
        exit 1
    fi
}
# Caelestia's README asks for the git version, not the latest tagged one. End4 builds a tagged version (v0.3.2)
# that also provides quickshell-git, so Caelestia would keep using it.
replace_conflicting_pkg quickshell quickshell-git
# A package from End4 depends on adw-gtk-theme-git by name, which would block the replacement.
replace_conflicting_pkg adw-gtk-theme adw-gtk-theme --assume-installed adw-gtk-theme-git

log "Installing the Caelestia CLI..."
install_desktop_pkgs caelestia-cli

# Caelestia backs up ~/.config to ~/.config.bak before overwriting files in it, but skips the backup
# if there already is one. The next CLI version writes ~/caelestia-backup.tar.zst instead and stops
# with an error if it exists. So move backups from earlier runs out of the way.
BACKUP_TIME=$(date +%Y-%m-%d_%H-%M-%S)
keep_old_backup() {
    [[ -e "$1" || -L "$1" ]] || return 0
    if ! as_user mv -T "$1" "$2"; then
        error "Failed to rename $1. Your configs were not changed."
        exit 1
    fi
    log "Renamed the earlier backup $1 to $2"
}
keep_old_backup "$HOME_DIR/.config.bak" "$HOME_DIR/.config.bak-$BACKUP_TIME"
keep_old_backup "$HOME_DIR/caelestia-backup.tar.zst" "$HOME_DIR/caelestia-backup-$BACKUP_TIME.tar.zst"

# Caelestia replaces the configs below after all packages are installed. If it stops halfway, a Hyprland desktop
# from before would be left with a mix of old and new files in ~/.config/hypr. So keep a copy to put back. The
# backup in ~/.config.bak can't be used for that: it is incomplete if Caelestia stopped while writing it.
CONFIG_BACKUP="$HOME_DIR/shorin-backup-$BACKUP_TIME/.config"
RESTORE_CONFIGS=false
# grant_temp_sudo sets an EXIT trap too, so this one also has to revoke the passwordless sudo.
cleanup() {
    trap '' INT
    rm -f "$SUDO_TEMP_FILE"
    if [[ "$RESTORE_CONFIGS" == true && -d "$CONFIG_BACKUP" ]]; then
        log "Restoring your previous configs..."
        as_user rsync -ac --delete "$CONFIG_BACKUP"/* "$HOME_DIR/.config/"
    fi
}
trap cleanup EXIT

for name in hypr fish foot fastfetch btop micro Thunar starship.toml; do
    [[ -e "$HOME_DIR/.config/$name" ]] || continue
    if ! as_user mkdir -p "$CONFIG_BACKUP" || ! as_user cp -a "$HOME_DIR/.config/$name" "$CONFIG_BACKUP/"; then
        error "Failed to back up ~/.config/$name. Your configs were not changed."
        exit 1
    fi
done
[[ ! -d "$CONFIG_BACKUP" ]] || log "Your previous configs were saved to $CONFIG_BACKUP"

# --noconfirm takes the default answer everywhere: ~/.config is backed up, only the default
# components are installed, and a setup from the old install.fish is migrated.
# The installer writes the GTK theme with dconf, which needs a session bus.
log "Installing the Caelestia dotfiles..."
RESTORE_CONFIGS=true
if exe as_user env -C "$HOME_DIR" dbus-run-session -- caelestia install --noconfirm; then
    RESTORE_CONFIGS=false
    # iNiR and DMS hook into the Hyprland session and would start next to Caelestia's panel. Keep them in niri.
    as_user rm -f "$HOME_DIR"/.config/systemd/user/hyprland-session.target.wants/{inir,dms}.service
    success "Caelestia installation completed."
else
    # Don't go on: enabling the display manager and marking this module as completed
    # would leave the user with a login screen but no desktop.
    error "Caelestia installation failed. Run the installer again to retry."
    exit 1
fi

# ==============================================================================
#  wallpaper
# ==============================================================================
section "Config" "wallpaper"

log "Deploying wallpapers..."
WALLPAPER_SOURCE_DIR="$PARENT_DIR/resources/Wallpapers"
# Caelestia's wallpaper switcher reads this directory by default
WALLPAPER_DIR="$HOME_DIR/Pictures/Wallpapers"
chown -R "$TARGET_USER:" "$WALLPAPER_SOURCE_DIR"
as_user mkdir -p "$WALLPAPER_DIR"
force_copy "$WALLPAPER_SOURCE_DIR/." "$WALLPAPER_DIR/"

# ==============================================================================
#  file manager
# ==============================================================================
section "config" "file manager"

# Caelestia installs thunar, gnome-keyring and polkit-gnome itself, but not the packages for thumbnails,
# archives and network shares. The desktop works without them.
install_optional_pkgs tumbler ffmpegthumbnailer poppler-glib gvfs-smb file-roller thunar-archive-plugin

# ==============================================================================
#  language & input method
# ==============================================================================
section "Config" "language & input method"

# Keep the fcitx5 setup of a user who already has one
if [ ! -f "$HOME_DIR/.config/fcitx5/profile" ]; then
    chown -R "$TARGET_USER:" "$PARENT_DIR/quickshell-dotfiles"
    force_copy "$PARENT_DIR/quickshell-dotfiles/." "$HOME_DIR/"
fi

# hypr-user.lua belongs to the user, Caelestia never overwrites it.
# Hyprland doesn't process XDG autostart entries, so fcitx5 has to be started here.
HYPR_USER_CONFIG="$HOME_DIR/.config/caelestia/hypr-user.lua"
if ! grep -qs "fcitx5" "$HYPR_USER_CONFIG"; then
    log "Writing language and fcitx5 settings to $HYPR_USER_CONFIG..."
    # Programs started from the shell inherit Hyprland's environment. Those started by D-Bus or systemd,
    # such as the file chooser, don't: "true" makes Hyprland export the language to them as well.
    as_user mkdir -p "$HOME_DIR/.config/caelestia"
    as_user tee -a "$HYPR_USER_CONFIG" >/dev/null <<'EOT'

-- language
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
#  6. dispaly manager
# ==============================================================================
section "Config" "Display Manager"

if [ "$SKIP_DM" = true ]; then
    log "Display Manager setup skipped (Conflict found or user opted out)."
else
    
    setup_ly
fi

section "End" "Module 04g (Caelestia) Completed"
