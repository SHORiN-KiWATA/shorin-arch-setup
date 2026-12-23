#!/bin/bash

# ==============================================================================
# 04b-kdeplasma-setup.sh - KDE Plasma Setup (FZF Menu + Robust Installation)
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PARENT_DIR="$(dirname "$SCRIPT_DIR")"
source "$SCRIPT_DIR/00-utils.sh"

check_root

# 初始化 Verify 列表
VERIFY_LIST="/tmp/shorin_install_verify.list"
rm -f "$VERIFY_LIST"

# Ensure FZF is installed
if ! command -v fzf &> /dev/null; then
    log "Installing dependency: fzf..."
    pacman -S --noconfirm fzf >/dev/null 2>&1
fi

section "Phase 4b" "KDE Plasma Environment"

# ------------------------------------------------------------------------------
# 0. Identify Target User & DM Check
# ------------------------------------------------------------------------------
detect_target_user
info_kv "Target" "$TARGET_USER"

# 调用 Utils 函数进行冲突检测 (会自动设置 $SKIP_DM 变量)
check_dm_conflict

# ------------------------------------------------------------------------------
# 1. Install KDE Plasma Base
# ------------------------------------------------------------------------------
section "Step 1/4" "Plasma Core"

log "Installing KDE Plasma Meta & Apps..."
KDE_PKGS="plasma-meta konsole dolphin kate firefox qt6-multimedia-ffmpeg pipewire-jack plasma-login-manager"
# Konsole 默认运行 fish，config.fish 每次启动都用到后面四个，缺了 ls、cat 就不能用
KDE_PKGS+=" fish starship zoxide eza bat"

# 注入 Verify 列表
echo "$KDE_PKGS" >> "$VERIFY_LIST"
# 已经由其他版本（例如 -git 版）满足的不再装，两者会冲突
MISSING_PKGS=$(pacman -T $KDE_PKGS)
if [ -n "$MISSING_PKGS" ] && ! exe pacman -S --noconfirm --needed $MISSING_PKGS; then
    error "Failed to install KDE Plasma. Check your network and run the installer again."
    exit 1
fi
success "KDE Plasma installed."

# NOPASSWD for yay (removed on every exit path; INT is reserved for skipping packages)
SUDO_TEMP_FILE="/etc/sudoers.d/99_shorin_installer_temp"
cleanup_sudo() {
    if [ -f "$SUDO_TEMP_FILE" ]; then
        rm -f "$SUDO_TEMP_FILE"
        log "Security: Temporary sudo privileges revoked."
    fi
}
trap cleanup_sudo EXIT
echo "$TARGET_USER ALL=(ALL) NOPASSWD: ALL" > "$SUDO_TEMP_FILE"
chmod 440 "$SUDO_TEMP_FILE"

# ------------------------------------------------------------------------------
# 2. Install Dependencies (FZF Selection + Retry Logic)
# ------------------------------------------------------------------------------
section "Step 2/4" "KDE Dependencies"

LIST_FILE="$PARENT_DIR/kde-applist.txt"

if [ -f "$LIST_FILE" ]; then
    
    SELECTED_APPS=()

    # ---------------------------------------------------------
    # 2.1 Countdown Logic
    # ---------------------------------------------------------
    if ! grep -q -vE "^\s*#|^\s*$" "$LIST_FILE"; then
        warn "App list is empty. Skipping."
    else
        echo ""
        echo -e "   Selected List: ${BOLD}$LIST_FILE${NC}"
        echo -e "   ${H_YELLOW}>>> Default installation will start in 60 seconds.${NC}"
        echo -e "   ${H_CYAN}>>> Press ANY KEY to customize selection...${NC}"

        if read -t 60 -n 1 -s -r; then
            USER_INTERVENTION=true
        else
            USER_INTERVENTION=false
        fi

        # ---------------------------------------------------------
        # 2.2 FZF Selection Logic
        # ---------------------------------------------------------
        SELECTED_RAW=""

        if [ "$USER_INTERVENTION" = true ]; then
            clear
            echo -e "\n  Loading package list..."

            # Visual: Name <TAB> # Description
            SELECTED_RAW=$(grep -vE "^\s*#|^\s*$" "$LIST_FILE" | \
                sed -E 's/[[:space:]]+#/\t#/' | \
                fzf --multi \
                    --layout=reverse \
                    --border \
                    --margin=1,2 \
                    --prompt="Search Pkg > " \
                    --pointer=">>" \
                    --marker="* " \
                    --delimiter=$'\t' \
                    --with-nth=1 \
                    --bind 'load:select-all' \
                    --bind 'ctrl-a:select-all,ctrl-d:deselect-all' \
                    --info=inline \
                    --header="[TAB] TOGGLE | [ENTER] INSTALL | [CTRL-D] DE-ALL | [CTRL-A] SE-ALL" \
                    --preview "echo {} | cut -f2 -d$'\t' | sed 's/^# //'" \
                    --preview-window=right:45%:wrap:border-left \
                    --color=dark \
                    --color=fg+:white,bg+:black \
                    --color=hl:blue,hl+:blue:bold \
                    --color=header:yellow:bold \
                    --color=info:magenta \
                    --color=prompt:cyan,pointer:cyan:bold,marker:green:bold \
                    --color=spinner:yellow)
            
            clear
            
            if [ -z "$SELECTED_RAW" ]; then
                warn "User cancelled selection. Skipping Step 2."
                # Empty arrays
            fi
        else
            log "Timeout reached (60s). Auto-confirming ALL packages."
            # Simulate FZF output for consistent processing
            SELECTED_RAW=$(grep -vE "^\s*#|^\s*$" "$LIST_FILE" | sed -E 's/[[:space:]]+#/\t#/')
        fi

        # ---------------------------------------------------------
        # 2.3 Parse Selection
        # ---------------------------------------------------------
        if [ -n "$SELECTED_RAW" ]; then
            # Extract Name (Before TAB)
            mapfile -t SELECTED_APPS < <(cut -f1 <<< "$SELECTED_RAW" | tr -d ' ')
        fi
    fi

    info_kv "Scheduled" "${#SELECTED_APPS[@]} packages"

    # ---------------------------------------------------------
    # 2.4 Install Applications
    # ---------------------------------------------------------
    mapfile -t MISSING_APPS < <(pacman -T "${SELECTED_APPS[@]}")

    # yay handles repo and AUR packages alike, so everything goes into one batch.
    if [ ${#MISSING_APPS[@]} -gt 0 ]; then
        log "Batch installing ${#MISSING_APPS[@]} packages..."
        exe as_user yay -S --noconfirm --needed --answerdiff=None --answerclean=None "${MISSING_APPS[@]}"

        log "Verifying batch installation..."
        FAILED_APPS=()
        # Only in this loop, Ctrl+C skips the current package instead of stopping the installer
        trap 'SKIP_REQUESTED=true; echo -e "\n   ${H_YELLOW}>>> Operation cancelled by user (Ctrl+C). Skipping...${NC}"' INT
        for pkg in "${MISSING_APPS[@]}"; do
            SKIP_REQUESTED=false
            for (( i=1; i<=3; i++ )); do
                pacman -T "$pkg" >/dev/null && break

                log "'$pkg' is not installed. Installing it individually ($i/3), press Ctrl+C to skip it..."
                exe as_user yay -S --noconfirm --needed --answerdiff=None --answerclean=None "$pkg"

                # yay exits with 1 on Ctrl+C, so the INT trap tells a skip from a failure.
                # pacman still finishes the package it is writing and holds the database lock.
                if [ "$SKIP_REQUESTED" = true ]; then
                    wait_for_pacman
                    break
                fi
            done

            pacman -T "$pkg" >/dev/null || FAILED_APPS+=("$pkg")
        done
        trap 'exit 130' INT

        # 可选的软件装不上不影响桌面，只警告。也不写进 Verify 列表，否则 05-verify 会停止安装
        if [ ${#FAILED_APPS[@]} -gt 0 ]; then
            warn "These packages were not installed: ${FAILED_APPS[*]}. To install them later, run: yay -S ${FAILED_APPS[*]}"
        else
            success "All selected packages are installed."
        fi
    elif [ ${#SELECTED_APPS[@]} -gt 0 ]; then
        log "All selected packages are already installed."
    fi

else
    warn "kde-applist.txt not found."
fi

# ------------------------------------------------------------------------------
# 3. Dotfiles Deployment
# ------------------------------------------------------------------------------
section "Step 3/4" "KDE Config Deployment"

DOTFILES_SOURCE="$PARENT_DIR/kde-dotfiles"

if [ -d "$DOTFILES_SOURCE" ]; then
    log "Deploying KDE configurations..."
    
    # 1. Backup Existing Configs
    BACKUP_NAME="config_backup_kde_$(date +%s).tar.gz"
    BACKUP_ITEMS=()
    for item in .config .vimrc .gtkrc-2.0; do
        [ -e "$HOME_DIR/$item" ] && BACKUP_ITEMS+=("$item")
    done
    if [ ${#BACKUP_ITEMS[@]} -gt 0 ]; then
        log "Backing up ${BACKUP_ITEMS[*]} to $BACKUP_NAME..."
        exe runuser -u "$TARGET_USER" -- tar -czf "$HOME_DIR/$BACKUP_NAME" -C "$HOME_DIR" "${BACKUP_ITEMS[@]}"
    fi
    
    # 2. Copy Dotfiles
    # Replace symlinked files instead of writing through them: the backup above
    # only stores the link, not the file it points to.
    log "Merging dotfiles into $HOME_DIR..."
    if ! exe cp -r --remove-destination "$DOTFILES_SOURCE/." "$HOME_DIR/"; then
        error "Failed to deploy KDE dotfiles."
        exit 1
    fi

    log "Fixing permissions..."
    exe chown "$TARGET_USER:" "$HOME_DIR/.vimrc" "$HOME_DIR/.gtkrc-2.0"
    exe chown -R "$TARGET_USER:" "$HOME_DIR/.config" "$HOME_DIR/.local"
    
    success "KDE Dotfiles applied and permissions fixed."
else
    warn "Folder 'kde-dotfiles' not found in repo. Skipping config."
fi

# ------------------------------------------------------------------------------
# 3.5 Deploy Resource Files (README)
# ------------------------------------------------------------------------------
log "Deploying desktop resources..."

SOURCE_README="$PARENT_DIR/resources/必看-KDE使用方法.md"
DESKTOP_DIR="$HOME_DIR/Desktop"

if [ ! -d "$DESKTOP_DIR" ]; then
    exe runuser -u "$TARGET_USER" -- mkdir -p "$DESKTOP_DIR"
fi

if [ -f "$SOURCE_README" ]; then
    log "Copying 必看-KDE使用方法.md..."
    exe cp "$SOURCE_README" "$DESKTOP_DIR/"
    exe chown "$TARGET_USER" "$DESKTOP_DIR/必看-KDE使用方法.md"
    success "Readme deployed."
else
    warn "resources/必看-KDE使用方法.md not found."
fi

# ------------------------------------------------------------------------------
# 4. Enable Display Manager (Plasma Login Manager)
# ------------------------------------------------------------------------------
section "Step 4/4" "Enable Display Manager"

if [ "$SKIP_DM" = true ]; then
    log "Display Manager setup skipped (Conflict found or user opted out)."
else
    if ! exe systemctl enable plasmalogin; then
        error "Failed to enable plasmalogin. The system would boot to a TTY."
        exit 1
    fi
fi

# === 隐藏多余的 Desktop 图标 ===
section "Config" "Hiding useless .desktop files"
log "Hiding useless .desktop files"
run_hide_desktop_file
# 这两个包可以在上面的菜单里取消勾选
if command -v shorin >/dev/null; then
    as_user shorin link
fi
if command -v litemiyu >/dev/null; then
    as_user litemiyu shellhook install --shell fish --replace
fi

# ------------------------------------------------------------------------------
# Cleanup
# ------------------------------------------------------------------------------
section "Cleanup" "Restoring State"
cleanup_sudo
success "Done."

log "Module 04b completed."
