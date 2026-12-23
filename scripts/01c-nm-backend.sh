#!/bin/bash

# ==============================================================================
# 01c-nm-backend.sh - Network Backend Configuration
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/00-utils.sh"

check_root

section "Optional" "Network Backend (iwd)"

# Check if NetworkManager is installed before attempting configuration
if pacman -Qi networkmanager &> /dev/null; then
    log "NetworkManager detected. Proceeding with iwd backend configuration..."
    
    log "Configuring NetworkManager to use iwd backend..."
    if ! exe pacman -S --noconfirm --needed iwd impala; then
        error "Failed to install iwd. The WiFi backend was not changed."
        exit 1
    fi
    exe systemctl enable iwd
    # Ensure directory exists
    if [ ! -d /etc/NetworkManager/conf.d ]; then
        mkdir -p /etc/NetworkManager/conf.d
    fi
    if [ -f /etc/NetworkManager/conf.d/wifi_backend.conf ];then
        rm /etc/NetworkManager/conf.d/wifi_backend.conf
    fi
    if [ ! -f /etc/NetworkManager/conf.d/iwd.conf  ];then
        echo -e "[device]\nwifi.backend=iwd" >> /etc/NetworkManager/conf.d/iwd.conf
        # WiFi profiles written for wpa_supplicant do not all work with iwd, so start clean.
        # They hold the user's passwords, so they are moved, not deleted. Wired, VPN and
        # other connections do not depend on the WiFi backend and stay.
        WIFI_BACKUP="/etc/NetworkManager/wifi-profiles-before-iwd"
        for profile in /etc/NetworkManager/system-connections/*; do
            if grep -qsE '^type=(wifi|802-11-wireless)$' "$profile"; then
                mkdir -p -m 700 "$WIFI_BACKUP"
                exe mv "$profile" "$WIFI_BACKUP/"
            fi
        done
        if [ -d "$WIFI_BACKUP" ]; then
            warn "Saved WiFi networks were moved to $WIFI_BACKUP. Enter your WiFi password again after rebooting."
        fi
    fi
    log "Notice: NetworkManager restart deferred. Changes will apply after reboot."
    success "Network backend configured (iwd)."
else
    log "NetworkManager not found. Skipping iwd configuration."
fi
