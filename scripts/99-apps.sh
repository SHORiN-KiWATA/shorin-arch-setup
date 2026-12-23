#!/bin/bash

# ==============================================================================
# 99-apps.sh - Common Applications (FZF Menu + Batch Install + Retry Logic)
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PARENT_DIR="$(dirname "$SCRIPT_DIR")"
source "$SCRIPT_DIR/00-utils.sh"

# --- [CONFIGURATION] ---
# LazyVim 硬性依赖列表 (Moved from niri-setup)
LAZYVIM_DEPS=("neovim" "ripgrep" "fd" "ttf-googlesanscode-nerd" "git" "tree-sitter-cli")

check_root

# Ensure FZF is installed
if ! command -v fzf &> /dev/null; then
    log "Installing dependency: fzf..."
    pacman -S --noconfirm fzf >/dev/null 2>&1
fi

# Until the installation starts, Ctrl+C skips this whole module.
trap 'echo -e "\n   ${H_YELLOW}>>> Operation cancelled by user (Ctrl+C). Skipping Common Apps...${NC}"; exit 0' INT

# ------------------------------------------------------------------------------
# 0. Identify Target User & Helper
# ------------------------------------------------------------------------------
section "Phase 5" "Common Applications"

log "Identifying target user..."
detect_target_user

if [[ -z "$TARGET_USER" ]] || ! id "$TARGET_USER" &>/dev/null; then
    error "Target user is missing. Run 02a-user.sh before 99-apps.sh."
    exit 1
fi
HOME_DIR="/home/$TARGET_USER"
info_kv "Target" "$TARGET_USER"

# ------------------------------------------------------------------------------
# 1. List Selection & User Prompt
# ------------------------------------------------------------------------------
if [ "$DESKTOP_ENV" == "kde" ]; then
    LIST_FILENAME="kde-common-applist.txt"
else
    LIST_FILENAME="common-applist.txt"
fi
LIST_FILE="$PARENT_DIR/$LIST_FILENAME"

APPS=()
FLATPAK_APPS=()
FAILED_PACKAGES=()
INSTALL_LAZYVIM=false

if [ ! -f "$LIST_FILE" ]; then
    warn "File $LIST_FILENAME not found. Skipping."
    trap - INT
    exit 0
fi

if ! grep -q -vE "^\s*#|^\s*$" "$LIST_FILE"; then
    warn "App list is empty. Skipping."
    trap - INT
    exit 0
fi

echo ""
echo -e "   Selected List: ${BOLD}$LIST_FILENAME${NC}"
echo -e "   ${H_YELLOW}>>> Do you want to CUSTOMIZE the application installation?${NC}"
echo ""

read -t 60 -p "   Please select[Y/n]: " choice
READ_STATUS=$?

SELECTED_RAW=""

# Case 1: Timeout (Auto Install ALL - Default to N)
if [ $READ_STATUS -ne 0 ]; then
    echo "" 
    warn "Timeout reached (60s). Auto-installing ALL applications from list..."
    SELECTED_RAW=$(grep -vE "^\s*#|^\s*$" "$LIST_FILE" | sed -E 's/[[:space:]]+#/\t#/')

# Case 2: User Input
else
    # Enter defaults to Y
    choice=${choice:-Y}
    if [[ "$choice" =~ ^[nN]$ ]]; then
        log "User chose to auto-install ALL applications without customization."
        SELECTED_RAW=$(grep -vE "^\s*#|^\s*$" "$LIST_FILE" | sed -E 's/[[:space:]]+#/\t#/')
    else
        clear
        echo -e "\n  Loading application list..."
        
        SELECTED_RAW=$(grep -vE "^\s*#|^\s*$" "$LIST_FILE" | \
            sed -E 's/[[:space:]]+#/\t#/' | \
            fzf --multi \
                --layout=reverse \
                --border \
                --margin=1,2 \
                --prompt="Search App > " \
                --pointer=">>" \
                --marker="* " \
                --delimiter=$'\t' \
                --with-nth=1 \
                --bind 'load:select-all' \
                --bind 'ctrl-a:select-all,ctrl-d:deselect-all,j:down,k:up' \
                --info=inline \
                --header="[TAB] TOGGLE | [ENTER] INSTALL | [CTRL-D] DE-ALL | [CTRL-A] SE-ALL" \
                --preview "echo {} | cut -f2 -d$'\t' | sed 's/^# //'" \
                --preview-window=down:45%:wrap:border-up \
                --color=dark \
                --color=fg+:white,bg+:black \
                --color=hl:blue,hl+:blue:bold \
                --color=header:yellow:bold \
                --color=info:magenta \
                --color=prompt:cyan,pointer:cyan:bold,marker:green:bold \
                --color=spinner:yellow)
        
        clear
        
        if [ -z "$SELECTED_RAW" ]; then
            log "Skipping application installation (User cancelled selection in FZF)."
            trap - INT
            exit 0
        fi
    fi
fi

# ------------------------------------------------------------------------------
# 2. Categorize Selection & Strip Prefixes (Includes LazyVim Check)
# ------------------------------------------------------------------------------
log "Processing selection..."

while IFS= read -r line; do
    raw_pkg=$(echo "$line" | cut -f1 -d$'\t' | xargs)
    [[ -z "$raw_pkg" ]] && continue

    # Check for LazyVim explicitly (Case insensitive check)
    if [[ "${raw_pkg,,}" == "lazyvim" ]]; then
        INSTALL_LAZYVIM=true
        APPS+=("${LAZYVIM_DEPS[@]}")
        info_kv "Config" "LazyVim detected" "Setup deferred to Post-Install"
        continue
    fi

    if [[ "$raw_pkg" == flatpak:* ]]; then
        clean_name="${raw_pkg#flatpak:}"
        FLATPAK_APPS+=("$clean_name")
    else
        APPS+=("$raw_pkg")
    fi
done <<< "$SELECTED_RAW"

info_kv "Scheduled" "Repo/AUR: ${#APPS[@]}" "Flatpak: ${#FLATPAK_APPS[@]}"

# ------------------------------------------------------------------------------
# 3. Install Applications
# ------------------------------------------------------------------------------

# From here on, Ctrl+C only skips the current step.
INTERRUPTED=false
trap 'INTERRUPTED=true; echo -e "\n   ${H_YELLOW}>>> Operation cancelled by user (Ctrl+C). Skipping...${NC}"' INT

# yay and makepkg only use sudo to run pacman. 02a-user.sh allows this without a
# password (/etc/sudoers.d/10-shorin-nopasswd), unless the user has an own rule in a
# file that sorts after it; then sudo asks for the password.

# On Ctrl+C yay quits at once, but pacman still finishes the package it is writing
# and keeps the database locked until then.
wait_for_pacman() {
    local i
    for (( i = 0; i < 300; i++ )); do
        [ -e /var/lib/pacman/db.lck ] && pgrep -x pacman >/dev/null || return 0
        [ "$i" -eq 0 ] && log "Waiting for pacman to finish the current package..."
        sleep 1
    done
    warn "pacman is still running after 5 minutes. The next steps may fail."
}

# --- A. Install Repo/AUR Apps (BATCH + RETRY) ---
if [ ${#APPS[@]} -gt 0 ]; then
    section "Step 1/2" "Repository & AUR Packages"

    APP_QUEUE=()
    while IFS= read -r pkg; do
        if pacman -Qi "$pkg" &>/dev/null; then
            log "Skipping '$pkg' (Already installed)."
        else
            APP_QUEUE+=("$pkg")
        fi
    done < <(printf '%s\n' "${APPS[@]}" | sort -u)

    if [ ${#APP_QUEUE[@]} -gt 0 ]; then
        info_kv "Installing" "${#APP_QUEUE[@]} packages via Pacman/Yay"

        INTERRUPTED=false
        if ! exe as_user yay -Syu --noconfirm --needed --answerdiff=None --answerclean=None "${APP_QUEUE[@]}"; then
            warn "Batch installation reported errors."
        fi
        [ "$INTERRUPTED" = true ] && wait_for_pacman

        # yay's exit code is not enough: it skips targets that do not exist and still
        # returns 0, and one failed AUR package makes it fail although the rest got
        # installed. Check every package instead.
        MISSING=()
        for pkg in "${APP_QUEUE[@]}"; do
            pacman -Qi "$pkg" &>/dev/null || MISSING+=("$pkg")
        done

        # Retry one by one. Finish the system upgrade first: installing new packages on
        # a system that is not upgraded is a partial upgrade.
        if [ ${#MISSING[@]} -gt 0 ] && [ "$INTERRUPTED" = false ]; then
            if exe pacman -Su --noconfirm; then
                for pkg in "${MISSING[@]}"; do
                    [ "$INTERRUPTED" = true ] && break
                    warn "'$pkg' is not installed. Retrying..."
                    exe as_user yay -S --noconfirm --needed --answerdiff=None --answerclean=None "$pkg"
                done
                [ "$INTERRUPTED" = true ] && wait_for_pacman
            else
                warn "The system upgrade failed. Not retrying the missing packages."
            fi
        fi

        for pkg in "${MISSING[@]}"; do
            pacman -Qi "$pkg" &>/dev/null && continue
            error "Failed to install: $pkg"
            FAILED_PACKAGES+=("$pkg")
        done
    else
        log "All packages are already installed."
    fi
fi

# --- B. Install Flatpak Apps (INDIVIDUAL MODE) ---
if [ ${#FLATPAK_APPS[@]} -gt 0 ]; then
    section "Step 2/2" "Flatpak Packages (Individual)"
    
    for app in "${FLATPAK_APPS[@]}"; do
        if flatpak info "$app" &>/dev/null; then
            log "Skipping '$app' (Already installed)."
            continue
        fi

        log "Installing Flatpak: $app ..."
        if ! exe flatpak install -y flathub "$app"; then
            error "Failed to install: $app"
            FAILED_PACKAGES+=("flatpak:$app")
        else
            success "Installed $app"
        fi
    done
fi

# ------------------------------------------------------------------------------
# 4. Environment & Additional Configs (Virt/LazyVim)
# ------------------------------------------------------------------------------
section "Post-Install" "System & App Tweaks"

# --- [NEW] Virtualization Configuration (Virt-Manager) ---
if pacman -Qi virt-manager &>/dev/null && ! systemd-detect-virt -q; then
  info_kv "Config" "Virt-Manager detected"
  
  # 1. 安装完整依赖。dnsmasq 是默认 NAT 网络必须的；
  #    装好 qemu 之后，virt-manager 第一次打开会自己连接 qemu:///system
  # 2. 添加用户组 (需要重新登录生效)
  # 3. 开启服务
  # 4. 默认 NAT 网络开机自动启动。用户自己删掉了这个网络时不管它
  log "Setting up QEMU/KVM, libvirtd and the default network..."
  if exe pacman -S --noconfirm --needed qemu-full virt-manager swtpm dnsmasq virt-viewer \
    && exe usermod -a -G libvirt "$TARGET_USER" \
    && exe systemctl enable --now libvirtd \
    && NETWORKS=$(virsh net-list --all --name) \
    && { ! grep -qx default <<< "$NETWORKS" || exe virsh net-autostart default; }; then
    # 刚升级过内核时加载不了网桥模块，要等重启
    if grep -qx default <<< "$NETWORKS" && ! virsh net-list --name | grep -qx default; then
      exe virsh net-start default || warn "The default network will start after reboot."
    fi
    success "Virtualization (KVM) configured."
  else
    error "Virtualization setup is incomplete. See the failed command above."
    FAILED_PACKAGES+=("virt-manager (QEMU/KVM setup)")
  fi
fi

# --- [MOVED] LazyVim Configuration ---
if [ "$INSTALL_LAZYVIM" = true ]; then
  section "Config" "Applying LazyVim Overrides"
  NVIM_CFG="$HOME_DIR/.config/nvim"

  # 上次克隆到一半被打断时留下的目录，不清掉 git 会拒绝克隆
  as_user rm -rf "$NVIM_CFG.lazyvim"

  if grep -qs "LazyVim/LazyVim" "$NVIM_CFG/lua/config/lazy.lua"; then
    log "LazyVim config already exists. Keeping it."
  elif exe as_user git clone https://github.com/LazyVim/starter "$NVIM_CFG.lazyvim"; then
    if [ -d "$NVIM_CFG" ]; then
      BACKUP_PATH="$HOME_DIR/.config/nvim.old.apps.$(date +%s)"
      warn "Collision detected. Moving existing nvim config to $BACKUP_PATH"
      mv "$NVIM_CFG" "$BACKUP_PATH"
    fi
    mv "$NVIM_CFG.lazyvim" "$NVIM_CFG"
    rm -rf "$NVIM_CFG/.git"
    
    # === 自动配置 fcitx5 切换 ===
    log "Applying fcitx5-remote fix to init.lua..."
    as_user bash -c "cat >> '$NVIM_CFG/init.lua'" << 'EOF'

-- fcitx5 状态切换与恢复
local fcitx_st = ""
vim.api.nvim_create_autocmd("InsertLeave", { callback = function() fcitx_st = vim.fn.system("fcitx5-remote"); vim.fn.jobstart("fcitx5-remote -c") end })
vim.api.nvim_create_autocmd("InsertEnter", { callback = function() if fcitx_st:match("2") then vim.fn.jobstart("fcitx5-remote -o") end end })
vim.api.nvim_create_autocmd("VimEnter", { callback = function() vim.fn.jobstart("fcitx5-remote -c") end })

EOF
    # =================================

    success "LazyVim installed (Override) with Fcitx5 fix."
  else
    error "Failed to clone LazyVim."
    FAILED_PACKAGES+=("lazyvim")
  fi
fi

# --- hide desktop ---

section "Config" "Hiding useless .desktop files"
log "Hiding useless .desktop files"
run_hide_desktop_file

# --- Post-Dotfiles Configuration: Firefox ---
if command -v firefox &>/dev/null; then
    section "Config" "Firefox UI Customization"

    # Only for users without a Firefox profile. ~/.mozilla/firefox is the old location;
    # if it exists, Firefox ignores ~/.config/mozilla.
    if [ -d "$HOME_DIR/.config/mozilla/firefox" ] || [ -d "$HOME_DIR/.mozilla/firefox" ]; then
        log "Firefox profile already exists. Keeping it."
    else
        log "Deploying Firefox profile..."
        as_user mkdir -p "$HOME_DIR/.config/mozilla"
        force_copy "$PARENT_DIR/resources/firefox" "$HOME_DIR/.config/mozilla/firefox"
    fi
fi

# --- mangohud --- 
section "Config" "MangoHud Configuration"
if command -v mangohud &>/dev/null; then 

    if [ -d "$HOME_DIR/.config/MangoHud" ]; then
        log "MangoHud config already exists."
    else
        log "Deploying MangoHud config..."
        force_copy "$PARENT_DIR/resources/MangoHud" "$HOME_DIR/.config/MangoHud"
    fi

fi 


# ------------------------------------------------------------------------------
# 5. Generate Failure Report
# ------------------------------------------------------------------------------
if [ ${#FAILED_PACKAGES[@]} -gt 0 ]; then
    DOCS_DIR="$HOME_DIR/Documents"
    REPORT_FILE="$DOCS_DIR/安装失败的软件.txt"
    
    if [ ! -d "$DOCS_DIR" ]; then as_user mkdir -p "$DOCS_DIR"; fi
    
    echo -e "\n========================================================" >> "$REPORT_FILE"
    echo -e " Installation Failure Report - $(date)" >> "$REPORT_FILE"
    echo -e "========================================================" >> "$REPORT_FILE"
    printf "%s\n" "${FAILED_PACKAGES[@]}" >> "$REPORT_FILE"
    
    chown "$TARGET_USER:$TARGET_USER" "$REPORT_FILE"
    
    echo ""
    warn "Some applications failed to install."
    warn "A report has been saved to:"
    echo -e "   ${BOLD}$REPORT_FILE${NC}"
else
    success "All scheduled applications processed successfully."
fi

# Reset Trap
trap - INT

log "Module 99-apps completed."
