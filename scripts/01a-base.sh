#!/bin/bash

# ==============================================================================
# 01a-base.sh - Base System Configuration
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/00-utils.sh"

check_root

log "Starting Phase 1: Base System Configuration..."

# ------------------------------------------------------------------------------
# 1. Set Global Default Editor
# ------------------------------------------------------------------------------
section "Step 1/6" "Global Default Editor"

TARGET_EDITOR="vim"

if command -v nvim &> /dev/null; then
    TARGET_EDITOR="nvim"
    log "Neovim detected."
    elif command -v nano &> /dev/null; then
    TARGET_EDITOR="nano"
    log "Nano detected."
else
    log "Neovim or Nano not found. Installing Vim..."
    if ! command -v vim &> /dev/null && ! exe pacman -S --noconfirm --needed gvim; then
        TARGET_EDITOR=""
        warn "Could not install an editor, so no default editor is set. To install one later, run: sudo pacman -S gvim"
    fi
fi

if [ -z "$TARGET_EDITOR" ]; then
    :
elif grep -q "^EDITOR=" /etc/environment; then
    exe sed -i "s/^EDITOR=.*/EDITOR=${TARGET_EDITOR}/" /etc/environment
else
    # exe handles simple commands, for redirection we wrap in bash -c or just run it
    # For simplicity in logging, we just run it and log success
    echo "EDITOR=${TARGET_EDITOR}" >> /etc/environment
fi
[ -z "$TARGET_EDITOR" ] || success "Global EDITOR set to: ${TARGET_EDITOR}"

# ------------------------------------------------------------------------------
# 2. Enable 32-bit (multilib) Repository
# ------------------------------------------------------------------------------
section "Step 2/6" "Multilib Repository"

if grep -q "^\[multilib\]" /etc/pacman.conf; then
    success "[multilib] is already enabled."
else
    log "Uncommenting [multilib]..."
    # Uncomment [multilib] and the following Include line
    exe sed -i "/\[multilib\]/,/Include/"'s/^#//' /etc/pacman.conf
    
    log "Refreshing database..."
    if ! system_upgrade; then
        error "Failed to refresh the databases after enabling [multilib]. Check your network."
        exit 1
    fi
    success "[multilib] enabled."
fi

# ------------------------------------------------------------------------------
# 3. Install Base Fonts
# ------------------------------------------------------------------------------
section "Step 3/6" "Base Fonts"

BASE_FONTS="ttf-liberation noto-fonts noto-fonts-cjk noto-fonts-emoji ttf-googlesanscode-nerd otf-font-awesome"
log "Installing base fonts..."
if exe pacman -S --noconfirm --needed $BASE_FONTS; then
    log "Base fonts installed."
else
    warn "Could not install the base fonts, so Chinese text and icons may show as boxes. To install them later, run: sudo pacman -S $BASE_FONTS"
fi

log "Installing terminus-font..."
if exe pacman -S --noconfirm --needed terminus-font; then
    log "Setting font for current session..."
    exe setfont ter-v28n
    
    log "Configuring permanent vconsole font..."
    if [ -f /etc/vconsole.conf ] && grep -q "^FONT=" /etc/vconsole.conf; then
        exe sed -i 's/^FONT=.*/FONT=ter-v28n/' /etc/vconsole.conf
    else
        echo "FONT=ter-v28n" >> /etc/vconsole.conf
    fi
    
    log "Restarting systemd-vconsole-setup..."
    exe systemctl restart systemd-vconsole-setup
    
    success "TTY font configured (ter-v28n)."
else
    # A font in vconsole.conf that does not exist makes systemd-vconsole-setup fail at every boot
    warn "Could not install terminus-font, so the TTY keeps its current font."
fi

# ------------------------------------------------------------------------------
# 4. Locale
# ------------------------------------------------------------------------------
section "Step 4/6" "Locale Configuration"

NEED_GENERATE=false

if locale -a | grep -iq "en_US.utf8"; then
    success "English locale (en_US.UTF-8) is active."
else
    log "Enabling en_US.UTF-8..."
    sed -i 's/^#\s*en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen
    NEED_GENERATE=true
fi

if locale -a | grep -iq "zh_CN.utf8"; then
    success "Chinese locale (zh_CN.UTF-8) is active."
else
    log "Enabling zh_CN.UTF-8..."
    sed -i 's/^#\s*zh_CN.UTF-8 UTF-8/zh_CN.UTF-8 UTF-8/' /etc/locale.gen
    NEED_GENERATE=true
fi

if [ "$NEED_GENERATE" = true ]; then
    log "Generating locales (this may take a moment)..."
    if exe locale-gen; then
        success "Locales generated successfully."
    else
        warn "Could not generate the locales, so the desktop may not show Chinese. To try again later, run: sudo locale-gen"
    fi
else
    success "All locales are already up to date."
fi

# ------------------------------------------------------------------------------
# 5. Configure archlinuxcn Repository
# ------------------------------------------------------------------------------
section "Step 5/6" "ArchLinuxCN Repository"

if grep -q "^\[archlinuxcn\]" /etc/pacman.conf; then
    success "archlinuxcn repository already exists."
else
    log "Adding archlinuxcn mirrors to pacman.conf..."
    
    echo "" >> /etc/pacman.conf
    echo "[archlinuxcn]" >> /etc/pacman.conf

    # Follow the Pre-Flight choice, with the same fallbacks
    if uses_mirrorz; then
        log "Main mirrorlist uses MirrorZ. Using MirrorZ for archlinuxcn too..."
        cat <<EOT >> /etc/pacman.conf
Server = https://mirrors.cernet.edu.cn/archlinuxcn/\$arch
Server = https://mirrors.ustc.edu.cn/archlinuxcn/\$arch
Server = https://mirrors.tuna.tsinghua.edu.cn/archlinuxcn/\$arch
EOT
    elif [ "$CN_MIRROR" == "1" ]; then
        log "Mainland China detected. Applying mainland mirrors..."
        cat <<EOT >> /etc/pacman.conf
Server = https://mirrors.ustc.edu.cn/archlinuxcn/\$arch
Server = https://mirrors.tuna.tsinghua.edu.cn/archlinuxcn/\$arch
Server = https://mirrors.hit.edu.cn/archlinuxcn/\$arch
Server = https://repo.huaweicloud.com/archlinuxcn/\$arch
EOT
    else
        log "Outside mainland China. Prepending global repo.archlinuxcn.org mirror..."
        cat <<EOT >> /etc/pacman.conf
Server = https://repo.archlinuxcn.org/\$arch
Server = https://mirrors.ustc.edu.cn/archlinuxcn/\$arch
Server = https://mirrors.tuna.tsinghua.edu.cn/archlinuxcn/\$arch
Server = https://mirrors.hit.edu.cn/archlinuxcn/\$arch
Server = https://repo.huaweicloud.com/archlinuxcn/\$arch
EOT
    fi
    success "archlinuxcn mirrors added."
fi

# Every later module needs yay, so stop here instead of failing one by one.
log "Installing archlinuxcn-keyring..."
if system_upgrade archlinuxcn-keyring; then
    success "ArchLinuxCN configured."
else
    error "archlinuxcn-keyring installation failed. Check your network."
    exit 1
fi
# ------------------------------------------------------------------------------
# 6. Install AUR Helpers
# ------------------------------------------------------------------------------
section "Step 6/6" "AUR Helpers"

# makepkg reads this after /etc/makepkg.conf and before the configuration of the user, and the last
# setting counts. So users can still turn debug packages on in ~/.makepkg.conf.
log "Turning off the extra -debug packages of software built from the AUR..."
mkdir -p /etc/makepkg.conf.d
echo 'OPTIONS+=(!debug)' > /etc/makepkg.conf.d/no-debug.conf

log "Installing yay and paru..."
if exe pacman -S --noconfirm --needed base-devel yay paru; then
    success "Helpers installed."
else
    error "AUR helpers installation failed. Check your network."
    exit 1
fi


# ------------------------------------------------------------------------------

log "Module 01 completed."
