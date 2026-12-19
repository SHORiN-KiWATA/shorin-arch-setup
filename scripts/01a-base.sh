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
    if ! command -v vim &> /dev/null; then
        exe pacman -S --noconfirm --needed gvim
    fi
fi

log "Setting EDITOR=$TARGET_EDITOR in /etc/environment..."

if grep -q "^EDITOR=" /etc/environment; then
    exe sed -i "s/^EDITOR=.*/EDITOR=${TARGET_EDITOR}/" /etc/environment
else
    # exe handles simple commands, for redirection we wrap in bash -c or just run it
    # For simplicity in logging, we just run it and log success
    echo "EDITOR=${TARGET_EDITOR}" >> /etc/environment
fi
success "Global EDITOR set to: ${TARGET_EDITOR}"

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
    exe pacman -Syu --noconfirm
    success "[multilib] enabled."
fi

# ------------------------------------------------------------------------------
# 3. Install Base Fonts
# ------------------------------------------------------------------------------
section "Step 3/6" "Base Fonts"

log "Installing adobe-source-han-serif-cn-fonts adobe-source-han-sans-cn-fonts , ttf-liberation, emoji..."
exe pacman -S --noconfirm --needed ttf-liberation noto-fonts noto-fonts-cjk noto-fonts-emoji ttf-googlesanscode-nerd otf-font-awesome
log "Base fonts installed."

log "Installing terminus-font..."
# 安装 terminus-font 包
exe pacman -S --noconfirm --needed terminus-font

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
        error "Locale generation failed."
    fi
else
    success "All locales are already up to date."
fi

# ------------------------------------------------------------------------------
# 5. Configure archlinuxcn Repository
# ------------------------------------------------------------------------------
section "Step 5/6" "ArchLinuxCN Repository"

if grep -q "\[archlinuxcn\]" /etc/pacman.conf; then
    success "archlinuxcn repository already exists."
else
    log "Adding archlinuxcn mirrors to pacman.conf..."
    
    # Timezone check: KISS approach, works reliably inside arch-chroot and host system
    LOCAL_TZ=""
    if [ -L /etc/localtime ]; then
        LOCAL_TZ=$(readlink -f /etc/localtime)
    fi
    
    # Follow the Pre-Flight choice: if the main mirrorlist is MirrorZ
    # (mirrors.cernet.edu.cn), archlinuxcn goes through MirrorZ as well.
    MAIN_SERVERS=$(grep -E '^[[:space:]]*Server[[:space:]]*=' /etc/pacman.d/mirrorlist 2>/dev/null || true)

    echo "" >> /etc/pacman.conf
    echo "[archlinuxcn]" >> /etc/pacman.conf

    if [[ -n "$MAIN_SERVERS" ]] && ! grep -qvF 'mirrors.cernet.edu.cn' <<<"$MAIN_SERVERS"; then
        log "Main mirrorlist uses MirrorZ. Using MirrorZ for archlinuxcn too..."
        cat <<EOT >> /etc/pacman.conf
Server = https://mirrors.cernet.edu.cn/archlinuxcn/\$arch
EOT
    elif [[ "$LOCAL_TZ" == *"Asia/Shanghai"* ]]; then
        log "Timezone is Asia/Shanghai. Applying mainland mirrors..."
        cat <<EOT >> /etc/pacman.conf
Server = https://mirrors.ustc.edu.cn/archlinuxcn/\$arch
Server = https://mirrors.tuna.tsinghua.edu.cn/archlinuxcn/\$arch
Server = https://mirrors.hit.edu.cn/archlinuxcn/\$arch
Server = https://repo.huaweicloud.com/archlinuxcn/\$arch
EOT
    else
        log "Non-Shanghai timezone detected. Prepending global repo.archlinuxcn.org mirror..."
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

log "Refreshing official archlinux-keyring first ..."
exe pacman -Sy --noconfirm archlinux-keyring

log "Upgrading system..."
exe pacman -Su --noconfirm

log "Installing archlinuxcn-keyring..."
if exe pacman -S --noconfirm --needed archlinuxcn-keyring; then
    success "ArchLinuxCN configured."
else
    error "archlinuxcn-keyring installation failed."
fi
# ------------------------------------------------------------------------------
# 6. Install AUR Helpers
# ------------------------------------------------------------------------------
section "Step 6/6" "AUR Helpers"

log "Installing yay and paru..."
if exe pacman -S --noconfirm --needed base-devel yay paru; then
    success "Helpers installed."
else
    error "AUR helpers installation failed."
fi


# ------------------------------------------------------------------------------

log "Module 01 completed."
