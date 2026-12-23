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
SUDO_TEMP_FILE="/etc/sudoers.d/99_shorin_installer_temp"
echo "$TARGET_USER ALL=(ALL) NOPASSWD: ALL" >"$SUDO_TEMP_FILE"
chmod 440 "$SUDO_TEMP_FILE"
log "Privilege escalation: Temporary passwordless sudo enabled."

cleanup_sudo() {
    if [ -f "$SUDO_TEMP_FILE" ]; then
        rm -f "$SUDO_TEMP_FILE"
        log "Security: Temporary sudo privileges revoked."
    fi
}
trap cleanup_sudo EXIT INT TERM

# ==============================================================================
#  4. Installation (Caelestia)
# ==============================================================================
section "Install" "Running Caelestia Installer"

VERIFY_LIST="/tmp/shorin_install_verify.list"
echo "caelestia-cli caelestia-shell hyprland" > "$VERIFY_LIST"

log "Installing the Caelestia CLI..."
if ! exe as_user yay -S --noconfirm --needed --answerdiff=None --answerclean=None caelestia-cli; then
    error "Failed to install caelestia-cli."
    exit 1
fi

# --noconfirm takes the default answer everywhere: ~/.config is backed up to ~/.config.bak,
# only the default components are installed, and a setup from the old install.fish is migrated.
# The installer writes the GTK theme with dconf, which needs a session bus.
log "Installing the Caelestia dotfiles..."
if exe as_user env -C "$HOME_DIR" dbus-run-session -- caelestia install --noconfirm; then
    success "Caelestia installation completed."
else
    # Don't go on: enabling the display manager and marking this module as completed
    # would leave the user with a login screen but no desktop.
    error "Caelestia installation failed. Run the installer again to retry."
    exit 1
fi

# ==============================================================================
#  file manager
# ==============================================================================
section "config" "file manager"

# Caelestia installs thunar itself, but not the packages for thumbnails, archives and network shares
FM_PKGS="thunar tumbler ffmpegthumbnailer poppler-glib gvfs-smb file-roller thunar-archive-plugin gnome-keyring polkit-gnome rime-wanxiang-gram-zh-hans"
echo "$FM_PKGS" >> "$VERIFY_LIST"
exe as_user yay -S --noconfirm --needed --answerdiff=None --answerclean=None $FM_PKGS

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
    warn "You will need to start your session manually from the TTY."
else
    
    setup_ly
fi

section "End" "Module 04g (Caelestia) Completed"
