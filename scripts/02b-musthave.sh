#!/bin/bash

# ==============================================================================
# 02b-musthave.sh - Essential Software & Drivers
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/00-utils.sh"

check_root

log ">>> Starting Phase 2: Essential (Must-have) Software & Drivers"

detect_target_user

if [[ -z "$TARGET_USER" ]] || ! id "$TARGET_USER" &>/dev/null; then
    error "Target user is missing. Run 02a-user.sh before 02b-musthave.sh."
    exit 1
fi

SUDO_TEMP_FILE="/etc/sudoers.d/99_shorin_installer_temp"
echo "$TARGET_USER ALL=(ALL) NOPASSWD: ALL" >"$SUDO_TEMP_FILE"
chmod 440 "$SUDO_TEMP_FILE"

cleanup_sudo() { rm -f "$SUDO_TEMP_FILE"; }
trap cleanup_sudo EXIT

# 装不上就停下来。重新运行时本模块会从头再来，已经装好的会跳过
install_pkgs() {
    if ! exe pacman -S --noconfirm --needed "$@"; then
        error "Failed to install: $*"
        warn "If pacman reports a package conflict above, remove the old package first. Then run the installer again."
        exit 1
    fi
}

# ------------------------------------------------------------------------------
# 1. Btrfs Assistants & GRUB Snapshot Integration
# ------------------------------------------------------------------------------
section "Step 1/8" "Btrfs Snapshot Integration"

ROOT_FSTYPE=$(findmnt -n -o FSTYPE /)
if [ "$ROOT_FSTYPE" == "btrfs" ]; then
    log "Btrfs detected. Installing advanced snapshot management tools..."
    
    install_pkgs btrfs-assistant xorg-xhost less
    success "Btrfs helper tools installed."
    
    if [ -f "/etc/default/grub" ] && command -v grub-mkconfig >/dev/null 2>&1; then
        log "Integrating snapshots into GRUB menu..."
        install_pkgs grub-btrfs inotify-tools
        
        # 开启监听服务并重新生成菜单（这次菜单里就会多出 Snapshots 选项了！）
        exe systemctl enable --now grub-btrfsd
        log "Regenerating GRUB Config with Snapshot entries..."
        exe grub-mkconfig -o /boot/grub/grub.cfg
        success "GRUB snapshot menu integration completed."
    fi
else
    log "Root is not Btrfs. Skipping Btrfs tool installation."
fi

# ------------------------------------------------------------------------------
# 2. Audio & Video
# ------------------------------------------------------------------------------
section "Step 2/8" "Audio & Video"

log "Installing firmware..."
install_pkgs sof-firmware alsa-ucm-conf alsa-firmware

log "Installing Pipewire stack..."
install_pkgs pipewire lib32-pipewire wireplumber pipewire-pulse pipewire-alsa pipewire-jack rtkit

exe systemctl --global enable pipewire pipewire-pulse wireplumber
success "Audio setup complete."

# ------------------------------------------------------------------------------
# 3. Input Method
# ------------------------------------------------------------------------------
section "Step 3/8" "Input Method (Fcitx5)"
# 补丁版和官方版冲突，--noconfirm 时 pacman 不会替换，所以先卸载官方版。
# 装了补丁版时 pacman -Qq fcitx5 输出的是补丁版的包名，不会再卸载一次
if [ "$(pacman -Qq fcitx5 2>/dev/null)" = "fcitx5" ]; then
    exe pacman -Rdd --noconfirm fcitx5
fi
if ! exe as_user yay -S --noconfirm --needed fcitx5-shorin-patched-git; then
    warn "Failed to install the patched fcitx5. Using the official one instead."
    pacman -T fcitx5 >/dev/null || install_pkgs fcitx5
fi
if exe as_user yay -S --noconfirm --needed fcitx5-configtool fcitx5-gtk fcitx5-qt fcitx5-rime rime-ice-git; then
    success "Fcitx5 installed."
else
    error "Failed to install the fcitx5 components."
    exit 1
fi

# ------------------------------------------------------------------------------
# 4. Bluetooth (Smart Detection)
# ------------------------------------------------------------------------------
section "Step 4/8" "Bluetooth"

# Ensure detection tools are present
log "Detecting Bluetooth hardware..."
install_pkgs usbutils pciutils

BT_FOUND=false

# 1. Check USB
if lsusb | grep -qi "bluetooth"; then BT_FOUND=true; fi
# 2. Check PCI
if lspci | grep -qi "bluetooth"; then BT_FOUND=true; fi
# 3. Check RFKill (it exits with 0 even when there is no device, so look at the output)
if [ -n "$(rfkill list bluetooth 2>/dev/null)" ]; then BT_FOUND=true; fi

if [ "$BT_FOUND" = true ]; then
    info_kv "Hardware" "Detected"
    
    log "Installing Bluez "
    install_pkgs bluez bluetui
    
    exe systemctl enable --now bluetooth
    success "Bluetooth service enabled."
else
    info_kv "Hardware" "Not Found"
    warn "No Bluetooth device detected. Skipping installation."
fi

# ------------------------------------------------------------------------------
# 5. Power
# ------------------------------------------------------------------------------
section "Step 5/8" "Power Management"

# 用户可能已经在用 tuned-ppd，它和这个包冲突，这时保留用户的选择
if exe pacman -S --noconfirm --needed power-profiles-daemon; then
    exe systemctl enable --now power-profiles-daemon
    success "Power profiles daemon enabled."
else
    warn "power-profiles-daemon was not installed. The current power management stays."
fi

# ------------------------------------------------------------------------------
# 6. Fastfetch
# ------------------------------------------------------------------------------
section "Step 6/8" "Useful Tools"

if exe pacman -S --noconfirm --needed fastfetch gdu btop cmatrix lolcat sl; then
    success "Useful tools installed."
else
    warn "Some useful tools could not be installed."
fi

if [ -n "$(lspci -d 1002::03xx)" ]; then
    log "AMD GPU detected. Installing rocm-smi-lib so btop can show it..."
    exe pacman -S --noconfirm --needed rocm-smi-lib
fi

# ------------------------------------------------------------------------------
# 7. Pacman UI
# ------------------------------------------------------------------------------
section "Step 7/8" "Pacman UI"

if grep -q "^ILoveCandy" /etc/pacman.conf; then
    success "Pacman candy progress bar is already enabled."
else
    log "Enabling pacman candy progress bar..."
    if grep -q "^#[[:space:]]*ILoveCandy" /etc/pacman.conf; then
        exe sed -i 's/^#[[:space:]]*ILoveCandy/ILoveCandy/' /etc/pacman.conf
        elif grep -q "^# Misc options" /etc/pacman.conf; then
        exe sed -i '/^# Misc options/a ILoveCandy' /etc/pacman.conf
    else
        echo "ILoveCandy" >> /etc/pacman.conf
    fi
    success "Pacman candy progress bar enabled."
fi

# ------------------------------------------------------------------------------
# 8. Flatpak
# ------------------------------------------------------------------------------
section "Step 8/8" "Flatpak"

install_pkgs flatpak
exe flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo

if [ "$CN_MIRROR" == "1" ]; then
    info_kv "Region" "China Optimization Active"
    select_flathub_mirror
else
    log "Using Global Sources."
fi

log "Module 02b completed."
