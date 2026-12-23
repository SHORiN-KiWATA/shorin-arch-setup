#!/bin/bash

# ==============================================================================
# 04b-kdeplasma-setup.sh - KDE Plasma Setup (FZF Menu + Robust Installation)
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PARENT_DIR="$(dirname "$SCRIPT_DIR")"
source "$SCRIPT_DIR/00-utils.sh"

check_root

# 初始化 Verify 列表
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

# NOPASSWD for yay
grant_temp_sudo

# ------------------------------------------------------------------------------
# 1. Install KDE Plasma Base
# ------------------------------------------------------------------------------
section "Step 1/4" "Plasma Core"

log "Installing KDE Plasma Meta & Apps..."
KDE_PKGS=(plasma-meta konsole dolphin kate firefox qt6-multimedia-ffmpeg pipewire-jack plasma-login-manager)
# Konsole 默认运行 fish，config.fish 每次启动都用到后面四个，缺了 ls、cat 就不能用
KDE_PKGS+=(fish starship zoxide eza bat)

# 截图工具 Spectacle 的文字识别用，装不上不影响桌面。要在 plasma-meta 之前装：
# tesseract 至少需要一种语言，到时一种都没有，--noconfirm 会选列表里的第一个，南非荷兰语
install_optional_pkgs tesseract-data-chi_sim tesseract-data-eng

install_desktop_pkgs "${KDE_PKGS[@]}"
success "KDE Plasma installed."

# ------------------------------------------------------------------------------
# 2. Install Dependencies (FZF Selection)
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
                log "User cancelled selection. Skipping Step 2."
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
    install_optional_pkgs "${SELECTED_APPS[@]}"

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
    
    # 内容不同的旧文件由 force_copy 备份到 ~/shorin-backup-<时间>
    force_copy "$DOTFILES_SOURCE/." "$HOME_DIR"
    success "KDE Dotfiles applied."
else
    warn "Folder 'kde-dotfiles' not found in repo. Skipping config."
fi

# ------------------------------------------------------------------------------
# 3.5 Deploy Resource Files (README)
# ------------------------------------------------------------------------------
log "Deploying desktop resources..."

SOURCE_README="$PARENT_DIR/resources/必看-KDE使用方法.md"

if [ -f "$SOURCE_README" ]; then
    log "Copying 必看-KDE使用方法.md..."
    force_copy "$SOURCE_README" "$HOME_DIR/Desktop"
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
    # --force：旧登录管理器卸载后可能留下失效的 display-manager.service 链接，不加会启用失败
    if ! exe systemctl enable --force plasmalogin; then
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

log "Module 04b completed."
