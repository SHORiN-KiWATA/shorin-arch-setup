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

grant_temp_sudo

# 装不上只警告：少了这里的东西，桌面仍然能用，结束画面会再列出一次。
# --ask 4：和已安装的包冲突时，在同一次事务里换掉旧包。不加的话，--noconfirm 会回答「不删除」并失败
install_pkgs() {
    if ! exe pacman -S --noconfirm --ask 4 --needed "$@"; then
        warn "Could not install: $*. To install them later, run: sudo pacman -S $*"
        return 1
    fi
}

# ------------------------------------------------------------------------------
# 1. Btrfs Assistants & GRUB Snapshot Integration
# ------------------------------------------------------------------------------
section "Step 1/8" "Btrfs Snapshot Integration"

ROOT_FSTYPE=$(findmnt -n -o FSTYPE /)
if [ "$ROOT_FSTYPE" == "btrfs" ]; then
    log "Btrfs detected. Installing advanced snapshot management tools..."
    
    install_pkgs btrfs-assistant xorg-xhost less && success "Btrfs helper tools installed."
    
    if [ -f "/etc/default/grub" ] && [ -d /boot/grub ] && command -v grub-mkconfig >/dev/null 2>&1; then
        log "Integrating snapshots into GRUB menu..."
        if install_pkgs grub-btrfs inotify-tools; then
            # 开启监听服务并重新生成菜单（这次菜单里就会多出 Snapshots 选项了！）
            exe systemctl enable --now grub-btrfsd
            log "Regenerating GRUB Config with Snapshot entries..."
            exe grub-mkconfig -o /boot/grub/grub.cfg
            success "GRUB snapshot menu integration completed."
        fi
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
# 和 pulseaudio、jack2 冲突，后者经常作为 ffmpeg 等包的依赖被装上
if install_pkgs pipewire lib32-pipewire wireplumber pipewire-pulse pipewire-alsa pipewire-jack rtkit; then
    exe systemctl --global enable pipewire pipewire-pulse wireplumber
    success "Audio setup complete."
fi

# ------------------------------------------------------------------------------
# 3. Input Method
# ------------------------------------------------------------------------------
section "Step 3/8" "Input Method (Fcitx5)"
# 补丁版和官方版冲突，--ask 4 让 pacman 直接换掉。yay 的 --useask 在 13.1.1 里没有作用。
# 补丁版装不上时，下面的 fcitx5-configtool 会作为依赖带上官方版
if ! exe as_user yay -S --noconfirm --ask 4 --needed fcitx5-shorin-patched-git; then
    warn "Could not install the patched fcitx5, so the official one is used. To replace it later, run: yay -S fcitx5-shorin-patched-git"
fi
# 桌面配置里的方案列表有 wubi86。缺少列表里的方案时，Rime 把整次部署算作失败
FCITX_PKGS="fcitx5-configtool fcitx5-gtk fcitx5-qt fcitx5-rime rime-ice-git rime-wubi"
if exe as_user yay -S --noconfirm --ask 4 --needed $FCITX_PKGS; then
    success "Fcitx5 installed."
else
    warn "Could not install the input method. To install it later, run: yay -S $FCITX_PKGS"
fi

# 可选的语言模型，让长句候选更准。下载 318 MiB，不装桌面时用不到
if [ "$DESKTOP_ENV" != "none" ] && ! exe as_user yay -S --noconfirm --needed rime-wanxiang-gram-zh-hans; then
    warn "Could not install the Rime language model. To install it later, run: yay -S rime-wanxiang-gram-zh-hans"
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
    if install_pkgs bluez bluetui; then
        exe systemctl enable --now bluetooth
        success "Bluetooth service enabled."
    fi
else
    info_kv "Hardware" "Not Found"
    log "No Bluetooth device detected. Skipping installation."
fi

# ------------------------------------------------------------------------------
# 5. Power
# ------------------------------------------------------------------------------
section "Step 5/8" "Power Management"

# tuned-ppd 和 tlp-pd 也提供 power-profiles-daemon，并和它冲突。用户装了哪个就保留哪个
PPD_PROVIDER=$(pacman -Qq power-profiles-daemon 2>/dev/null)
if [ -n "$PPD_PROVIDER" ] && [ "$PPD_PROVIDER" != "power-profiles-daemon" ]; then
    log "$PPD_PROVIDER is already installed. Keeping it."
elif install_pkgs power-profiles-daemon; then
    exe systemctl enable --now power-profiles-daemon
    success "Power profiles daemon enabled."
fi

# ------------------------------------------------------------------------------
# 6. Fastfetch
# ------------------------------------------------------------------------------
section "Step 6/8" "Useful Tools"

install_pkgs fastfetch gdu btop cmatrix lolcat sl && success "Useful tools installed."

if [ -n "$(lspci -d 1002::03xx)" ]; then
    log "AMD GPU detected. Installing rocm-smi-lib so btop can show it..."
    install_pkgs rocm-smi-lib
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

FLATHUB_REPO="https://dl.flathub.org/repo/flathub.flatpakrepo"
if install_pkgs flatpak; then
    if ! exe flatpak remote-add --if-not-exists flathub "$FLATHUB_REPO"; then
        warn "Could not add Flathub, so Flatpak apps cannot be installed. To add it later, run: sudo flatpak remote-add --if-not-exists flathub $FLATHUB_REPO"
    elif [ "$CN_MIRROR" == "1" ]; then
        info_kv "Region" "China Optimization Active"
        select_flathub_mirror
    else
        log "Using Global Sources."
    fi
fi

log "Module 02b completed."
