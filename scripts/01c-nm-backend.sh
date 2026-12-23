#!/bin/bash

# ==============================================================================
# 01c-nm-backend.sh - Network Backend Configuration
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/00-utils.sh"

check_root

section "Optional" "Network Backend (iwd)"

# Check if NetworkManager is installed before attempting configuration
if ! pacman -Qi networkmanager &> /dev/null; then
    log "NetworkManager not found. Skipping iwd configuration."
elif NetworkManager --print-config | grep -q '^wifi.backend=iwd'; then
    # For example "Network Manager (iwd backend)" in archinstall. The saved WiFi networks work already.
    log "NetworkManager already uses iwd. Nothing to change."
else
    log "NetworkManager detected. Proceeding with iwd backend configuration..."
    
    log "Configuring NetworkManager to use iwd backend..."
    if ! exe pacman -S --noconfirm --needed iwd impala; then
        error "Failed to install iwd. The WiFi backend was not changed."
        exit 1
    fi
    exe systemctl enable iwd
    
    # NetworkManager does not connect to WiFi profiles written for wpa_supplicant by itself after the
    # switch, and connecting by hand can fail. They hold the user's passwords, so they are moved, not
    # deleted. Wired, VPN and other connections do not depend on the WiFi backend and stay.
    WIFI_BACKUP="/etc/NetworkManager/wifi-profiles-before-iwd"
    for profile in /etc/NetworkManager/system-connections/*; do
        if grep -qsE '^type=(wifi|802-11-wireless)$' "$profile"; then
            mkdir -p -m 700 "$WIFI_BACKUP"
            exe mv "$profile" "$WIFI_BACKUP/"
        fi
    done
    
    mkdir -p /etc/NetworkManager/conf.d
    # This file is read after iwd.conf and would override it
    rm -f /etc/NetworkManager/conf.d/wifi_backend.conf
    echo -e "[device]\nwifi.backend=iwd" > /etc/NetworkManager/conf.d/iwd.conf
    
    if [ -d "$WIFI_BACKUP" ]; then
        warn "After rebooting, connect to your WiFi again and enter its password. The previous WiFi settings are in $WIFI_BACKUP."
    fi
    log "Notice: NetworkManager restart deferred. Changes will apply after reboot."
    success "Network backend configured (iwd)."
fi
