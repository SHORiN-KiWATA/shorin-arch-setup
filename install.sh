#!/bin/bash

export SHELL=$(command -v bash)

# ==============================================================================
# Shorin Arch Setup - Main Installer (v1.2)
# ==============================================================================

BASE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPTS_DIR="$BASE_DIR/scripts"
STATE_FILE="$BASE_DIR/.install_progress"

# --- Source Visual Engine ---
if [ -f "$SCRIPTS_DIR/00-utils.sh" ]; then
    source "$SCRIPTS_DIR/00-utils.sh"
else
    echo "Error: 00-utils.sh not found."
    exit 1
fi

# --- Global Cleanup on Exit ---
# Modules grant temporary passwordless sudo and remove it themselves. If one fails
# before that, the files are removed here, so they never outlive the installer.
# /tmp/shorin_install_user stays: a resumed run must keep the same target user
# (02a-user.sh clears it on a fresh run).
cleanup() {
    # The second file comes from older versions of the installer, which could leave it behind
    rm -f /etc/sudoers.d/99_shorin_installer_temp /etc/sudoers.d/99_shorin_installer_apps
    # What went wrong in an unfinished step is repeated or solved in the next run, so the
    # summary at the end leaves it out
    [ ! -f "$TEMP_LOG_FILE" ] || sed -i -E "$((LOG_DONE + 1)),\$ s/ \[(WARN|ERROR)\] / [\1 (UNFINISHED STEP)] /" "$TEMP_LOG_FILE"
    tput cnorm
}
LOG_DONE=$(wc -l < "$TEMP_LOG_FILE")
trap cleanup EXIT

# --- Environment ---
export DEBUG=${DEBUG:-0}
# Mainland China is detected once here; the modules only read CN_MIRROR.
export CN_MIRROR=${CN_MIRROR:-0}
if [[ "$(readlink -f /etc/localtime)" =~ Asia/(Shanghai|Chongqing|Urumqi|Harbin)$ ]] || [ "$DEBUG" == "1" ]; then
    CN_MIRROR=1
fi

check_root
chmod +x "$SCRIPTS_DIR"/*.sh

# --- ASCII Banners ---
banner1() {
cat << "EOF"
  ██████  ██   ██  ██████  ███████ ██ ███    ██
  ██      ██   ██ ██    ██ ██   ██   ██ ██  ██
  ███████ ███████ ██    ██ ██████  ██ ██ ██  ██
       ██ ██   ██ ██    ██ ██   ██ ██ ██  ██ ██
  ██████  ██   ██  ██████  ██   ██ ██ ██   ████
EOF
}

export SHORIN_BANNER_IDX=0

show_banner() {
    clear
    echo -e "${H_CYAN}"
    case $SHORIN_BANNER_IDX in
        0) banner1 ;;
    esac
    echo -e "${NC}"
    echo -e "${DIM}   :: Arch Linux Automation ::${NC}"
    echo -e ""
}

# --- Desktop Selection Menu (FZF Powered) ---
select_desktop() {
    if ! command -v fzf &> /dev/null; then
        echo -e "   ${DIM}Installing fzf for interactive menu...${NC}"
        if ! pacman -S --noconfirm --needed fzf >/dev/null; then
            error "Could not install fzf, which the menus need. Run 'pacman -Syu' and start the installer again."
            exit 1
        fi
    fi
    
    local MENU_ITEMS=(
        "No_Desktop|none"
        "Surprise Me!|random"
        ""
        "KDE_Plasma ${H_YELLOW}(Recommended)${NC}|kde"
        "GNOME |gnome"
        ""
        "Shorin_DMS_Niri ${H_YELLOW}(Recommended)${NC}|shorindmsgit"
        "Shorin_Niri|shorinniri"
        #"Shorin_Noctalia_Niri|shorinnocniri"
        "Minimal_Niri|minimalniri"
        "Minimal_Labwc|minimallabwc"
        ""
        "Quickshell: End4--illogical_impulse|end4"
        "Quickshell: DMS--Dux Shell|dms"
        "Quickshell: Caelestia|caelestia"
        "Quickshell: iNiR|inir"
    )
    
    while true; do
        show_banner
        
        local fzf_list=()
        local idx=1
        for item in "${MENU_ITEMS[@]}"; do
            [[ -z "$item" ]] && continue
            
            local name="${item%%|*}"
            local val="${item##*|}"
            local colored_idx="${H_CYAN}[${idx}]${NC}"
            
            if [ $idx -lt 10 ]; then
                fzf_list+=("${colored_idx}   ${name}\t${val}\t${name}")
            else
                fzf_list+=("${colored_idx}  ${name}\t${val}\t${name}")
            fi
            ((idx++))
        done
        
        local selected
        selected=$(printf "%b\n" "${fzf_list[@]}" | sed '/^[[:space:]]*$/d' | fzf \
            --ansi \
            --delimiter='\t' \
            --with-nth=1 \
            --info=hidden \
            --layout=reverse \
            --border="rounded" \
            --border-label="  Select Desktop Environment  " \
            --border-label-pos=5 \
            --color="marker:cyan,pointer:cyan,label:yellow" \
            --header=" [J/K] Select | [Enter] confirm" \
            --pointer=">" \
            --bind 'j:down,k:up,ctrl-c:abort,esc:abort' \
        --height=~20)
        
        local fzf_status=$?
        
        if [ $fzf_status -eq 130 ]; then
            echo -e "\n   ${H_RED}>>> Installation aborted by user.${NC}"
            exit 130
        elif [ $fzf_status -gt 1 ]; then
            error "The menu could not be shown (fzf exit code $fzf_status)."
            exit 1
        fi
        
        if [ -z "$selected" ]; then continue; fi
        
        export DESKTOP_ENV="$(echo "$selected" | awk -F'\t' '{print $2}')"
        local selected_name="$(echo "$selected" | awk -F'\t' '{print $3}')"
        
        if [ "$DESKTOP_ENV" == "random" ]; then
            local POOL=()
            for item in "${MENU_ITEMS[@]}"; do
                [[ -z "$item" ]] && continue
                local oid="${item##*|}"
                if [[ "$oid" != "none" && "$oid" != "random" ]]; then
                    POOL+=("$item")
                fi
            done
            
            local rand_idx=$(( RANDOM % ${#POOL[@]} ))
            local final_item="${POOL[$rand_idx]}"
            local final_name="${final_item%%|*}"
            export DESKTOP_ENV="${final_item##*|}"
            
            echo -e "\n   ${H_CYAN}>>> Randomly selected:${NC} ${BOLD}${final_name}${NC}"
            read -p "$(echo -e "   ${H_YELLOW}Continue with this selection? [Y/n]: ${NC}")" confirm
            
            if [[ "${confirm,,}" == "n" ]]; then continue; else break; fi
        else
            log "Selected: ${selected_name}"
            sleep 0.5
            break
        fi
    done
}

# --- Optional Modules Selection Menu (FZF Powered) ---
select_optional_modules() {
    local OPTIONAL_MENU=(
        "Shorin Arch Repository|01b-shorin-arch.sh"
        "IWD WiFi Backend|01c-nm-backend.sh"
        "Windows Linux Dualboot Setup|02c-dualboot-fix.sh"
        "Hardware Drivers|03b-gpu-driver.sh"
        "Grub Themes|07-grub-theme.sh"
        "Common Apps|99-apps.sh"
    )
    
    show_banner
    
    local fzf_list=()
    for item in "${OPTIONAL_MENU[@]}"; do
        local name="${item%%|*}"
        local val="${item##*|}"
        fzf_list+=("  ${name}\t${val}")
    done
    
    # 核心修复：引入 --expect=ctrl-x,enter 来拦截按键动作
    local selected_raw
    selected_raw=$(printf "%b\n" "${fzf_list[@]}" | fzf \
        --multi \
        --delimiter='\t' \
        --with-nth=1 \
        --layout=reverse \
        --border="rounded" \
        --border-label="  Select Optional Modules  " \
        --border-label-pos=5 \
        --color="marker:cyan,pointer:cyan,label:yellow" \
        --header=" [TAB]: Toggle | [CTRL-X]: Skip All | [ENTER]: Confirm " \
        --pointer=">" \
        --expect=ctrl-x,enter \
        --bind 'start:select-all,ctrl-a:select-all,ctrl-d:deselect-all,ctrl-c:abort,esc:abort,j:down,k:up' \
    --height=~20)
    
    local fzf_status=$?
    if [ $fzf_status -eq 130 ]; then
        echo -e "\n   ${H_RED}>>> Installation aborted by user.${NC}"
        exit 130
    elif [ $fzf_status -gt 1 ]; then
        error "The menu could not be shown (fzf exit code $fzf_status)."
        exit 1
    fi
    
    OPTIONAL_MODULES=()
    
    if [ -n "$selected_raw" ]; then
        # 解析 FZF 输出：第一行是按下的键，后面是选中的内容
        local key
        key=$(head -n 1 <<< "$selected_raw")
        local selected_items
        selected_items=$(sed '1d' <<< "$selected_raw")

        # 完美解决“回车默认选中光标项”的问题：用户直接按 Ctrl-X 即可退出并清空
        if [[ "$key" == "ctrl-x" ]]; then
            log "Skipping all optional modules..."
            sleep 0.5
        else
            if [ -n "$selected_items" ]; then
                # 利用 awk 过滤掉空行，防止产生空元素
                mapfile -t OPTIONAL_MODULES < <(echo "$selected_items" | awk -F'\t' '{if ($2 != "") print $2}')
            fi
        fi
    fi
}

sys_dashboard() {
    echo -e "${H_BLUE}╔════ SYSTEM DIAGNOSTICS ══════════════════════════════╗${NC}"
    echo -e "${H_BLUE}║${NC} ${BOLD}Kernel${NC}   : $(uname -r)"
    echo -e "${H_BLUE}║${NC} ${BOLD}User${NC}     : $(whoami)"
    echo -e "${H_BLUE}║${NC} ${BOLD}Desktop${NC}  : ${H_CYAN}${DESKTOP_ENV^^}${NC}"
    echo -e "${H_BLUE}║${NC} ${BOLD}Modules${NC}  : ${#OPTIONAL_MODULES[@]} optional module(s) selected"
    
    if [ "$DEBUG" == "1" ]; then
        echo -e "${H_BLUE}║${NC} ${BOLD}Network${NC}  : ${H_RED}DEBUG FORCE (CN Mode)${NC}"
    elif [ "$CN_MIRROR" == "1" ]; then
        echo -e "${H_BLUE}║${NC} ${BOLD}Network${NC}  : ${H_YELLOW}CN Optimized${NC}"
    else
        echo -e "${H_BLUE}║${NC} ${BOLD}Network${NC}  : Global Default"
    fi
    
    if [ -f "$STATE_FILE" ]; then
        done_count=$(wc -l < "$STATE_FILE")
        echo -e "${H_BLUE}║${NC} ${BOLD}Progress${NC} : Resuming ($done_count steps recorded)"
    fi
    echo -e "${H_BLUE}╚══════════════════════════════════════════════════════╝${NC}"
    echo ""
}

# --- Main Execution ---

if [ ! -f "$STATE_FILE" ]; then touch "$STATE_FILE"; fi

# The desktop module writes this list for 05-verify-desktop.sh. One left by an earlier
# run may belong to another desktop and would fail the check.
rm -f "$VERIFY_LIST"

log "Initializing installer sequence..."
sleep 0.5

select_desktop
select_optional_modules
clear
show_banner
sys_dashboard

MANDATORY_MODULES=(
    "00-btrfs-init.sh"
    "01a-base.sh"
    "02a-user.sh"
    "02b-musthave.sh"
    "03c-snapshot-before-desktop.sh"
    "05-verify-desktop.sh"
)

ALL_MODULES=("${MANDATORY_MODULES[@]}" "${OPTIONAL_MODULES[@]}")

# SESSION is the name of the login session, see select_ly_session in 00-utils.sh
case "$DESKTOP_ENV" in
    shorinniri)    ALL_MODULES+=("04-niri-setup.sh");                         SESSION=niri ;;
    minimalniri)   ALL_MODULES+=("04j-minimal-niri.sh");                      SESSION=niri ;;
    kde)           ALL_MODULES+=("04b-kdeplasma-setup.sh");                   SESSION=plasma ;;
    end4)          ALL_MODULES+=("04e-illogical-impulse-end4-quickshell.sh"); SESSION=hyprland ;;
    dms)           ALL_MODULES+=("04c-dms-quickshell.sh");                    SESSION=niri ;;
    inir)          ALL_MODULES+=("04m-inir-quickshell.sh");                   SESSION=niri ;;
    shorindmsgit)  ALL_MODULES+=("04h-shorindms-quickshell.sh");              SESSION=niri ;;
    shorinnocniri) ALL_MODULES+=("04k-shorin-noctalia-quickshell.sh");        SESSION=niri ;;
    caelestia)     ALL_MODULES+=("04g-caelestia-quickshell.sh");              SESSION=hyprland ;;
    gnome)         ALL_MODULES+=("04d-gnome.sh");                             SESSION=gnome ;;
    minimallabwc)  ALL_MODULES+=("04l-minimal-labwc.sh");                     SESSION=labwc ;;
    none)          log "Skipping Desktop Environment installation." ;;
    *)             warn "Unknown selection, skipping desktop setup." ;;
esac

mapfile -t MODULES < <(printf "%s\n" "${ALL_MODULES[@]}" | sort -u)

TOTAL_STEPS=${#MODULES[@]}
CURRENT_STEP=0

# Before any package changes, because select_ly_session needs the old order
LY_SESSIONS_BEFORE=$(list_ly_sessions)

# --- Mirrorlist (State Aware) ---
section "Pre-Flight" "Mirrorlist Optimization"

# MirrorZ (mirrors.cernet.edu.cn) redirects every request to a suitable China
# mirror, so in mainland China this list never needs refreshing (mirror-update and
# sysup leave it alone). It can redirect to a mirror that does not answer. pacman
# then continues with USTC and TUNA.
# If the chosen method fails, the existing mirrorlist is kept.
CHINA_SERVERS='Server = https://mirrors.cernet.edu.cn/archlinux/$repo/os/$arch
Server = https://mirrors.ustc.edu.cn/archlinux/$repo/os/$arch
Server = https://mirrors.tuna.tsinghua.edu.cn/archlinux/$repo/os/$arch'

if grep -q "^REFLECTOR_DONE$" "$STATE_FILE"; then
    echo -e "   ${H_GREEN}✔${NC} Mirrorlist previously optimized."
    echo -e "   ${DIM}   Skipping mirror steps (Resume Mode)...${NC}"
else
    REFLECTOR_ARGS="--protocol https -a 12 -f 10 --sort rate --save /etc/pacman.d/mirrorlist --verbose"

    MIRROR_DONE=0
    if [ "$CN_MIRROR" == "1" ]; then
        echo ""
        log "Mainland China detected. Checking MirrorZ (mirrors.cernet.edu.cn)..."
        if [[ "$(curl -fsSL --max-time 8 https://mirrors.cernet.edu.cn/archlinux/lastsync 2>/dev/null)" =~ ^[0-9]+$ ]]; then
            echo -e "   ${H_CYAN}MirrorZ redirects to a suitable China mirror automatically and never needs updating.${NC}"
            read -t 60 -p "$(echo -e "   ${H_CYAN}Use MirrorZ? [Y/n] (Default Yes in 60s): ${NC}")" choice
            if [ $? -ne 0 ]; then echo ""; fi
            choice=${choice:-Y}

            if [[ ! "$choice" =~ ^[Nn]$ ]]; then
                if printf '# MirrorZ (mirrors.cernet.edu.cn), then USTC and TUNA as fallbacks\n%s\n' "$CHINA_SERVERS" > /etc/pacman.d/mirrorlist; then
                    success "Mirrorlist set to MirrorZ."
                    MIRROR_DONE=1
                else
                    warn "Could not write /etc/pacman.d/mirrorlist. Continuing with existing mirrors."
                fi
            else
                log "Keeping existing mirrors."
            fi
        else
            warn "Could not reach MirrorZ. Continuing with existing mirrors."
        fi
    else
        echo ""
        echo -e "${H_CYAN}Mirror refresh with Reflector is recommended outside China.${NC}"
        read -t 60 -p "$(echo -e "   ${H_CYAN}Run Reflector?[Y/n] (Default Yes in 60s): ${NC}")" choice
        if [ $? -ne 0 ]; then echo ""; fi
        choice=${choice:-Y}

        if [[ ! "$choice" =~ ^[Nn]$ ]]; then
            log "Checking Reflector..."
            if exe pacman -S --noconfirm --needed reflector; then
                log "Detecting location for optimization..."
                COUNTRY_CODE=$(curl -fsS --max-time 2 https://ipinfo.io/country 2>/dev/null | tr -d '[:space:]')

                if [[ "$COUNTRY_CODE" =~ ^[A-Za-z]{2}$ ]]; then
                    info_kv "Country" "$COUNTRY_CODE" "(Auto-detected)"
                    log "Running Reflector for $COUNTRY_CODE..."
                    if exe reflector $REFLECTOR_ARGS -c "$COUNTRY_CODE"; then
                        # A mirror can have the new databases before the new packages. The others are
                        # older then, so all of them answer 404. The official mirror has everything.
                        grep -qE '^Server.*geo\.mirror\.pkgbuild\.com' /etc/pacman.d/mirrorlist ||
                            echo 'Server = https://geo.mirror.pkgbuild.com/$repo/os/$arch' >> /etc/pacman.d/mirrorlist
                        success "Mirrors updated."
                        MIRROR_DONE=1
                    else
                        warn "Reflector failed. Continuing with existing mirrors."
                    fi
                else
                    warn "Could not detect country. Continuing with existing mirrors."
                fi
            else
                warn "Could not install Reflector. Continuing with existing mirrors."
            fi
        else
            log "Skipping mirror refresh."
        fi
    fi

    if [ "$MIRROR_DONE" -eq 1 ]; then
        echo "REFLECTOR_DONE" >> "$STATE_FILE"
    fi
fi

# The command from the README downloads everything again and starts from the beginning.
# sudo drops the proxy settings of the user, so name those that are set, like strap.sh does.
PROXY_VARS=$(compgen -e | grep -ixE '(http|https|all|no)_proxy' | paste -sd,)
RESUME_HINT="To continue from this step, run: ${SUDO_USER:+sudo ${PROXY_VARS:+--preserve-env=$PROXY_VARS }}bash $BASE_DIR/install.sh
     If the computer was restarted since, run the command from the README again."

interrupted() {
    # Pressed again while it waits for pacman: stop at once, the next run does the rest
    trap 'exit 130' INT
    echo ""
    log "Script interrupted by user (Ctrl+C)."
    # This also waits for pacman. Otherwise the next run finds the database locked.
    finish_interrupted_packages just_now
    log "$RESUME_HINT"
    exit 130
}

# --- Global Update ---
section "Pre-Flight" "System update"
log "Ensuring system is up-to-date..."
trap interrupted INT
finish_interrupted_packages

# The keyring goes first: with an outdated one, signature checks of the other packages fail.
# -yy, because the mirror may have just changed.
# force_copy (00-utils.sh) needs rsync, which is not part of a base system.
if exe pacman -Syy --noconfirm --needed archlinux-keyring && system_upgrade rsync; then
    success "System Updated."
else
    error "System update failed. The messages from pacman above show the reason."
    exit 1
fi

# --- Module Loop ---
for module in "${MODULES[@]}"; do
    [[ -z "$module" ]] && continue
    
    CURRENT_STEP=$((CURRENT_STEP + 1))
    script_path="$SCRIPTS_DIR/$module"
    
    if [ ! -f "$script_path" ]; then
        error "Module not found: $module"
        continue
    fi
    
    if grep -q "^${module}$" "$STATE_FILE"; then
        echo -e "   ${H_GREEN}✔${NC} Module ${BOLD}${module}${NC} already completed."
        echo -e "   ${DIM}   Skipping... (Delete .install_progress to force run)${NC}"
        continue
    fi
    
    section "Module ${CURRENT_STEP}/${TOTAL_STEPS}" "$module"
    
    # On Ctrl+C the module exits with 130. This script keeps running to clean up after it.
    trap : INT
    bash "$script_path"
    exit_code=$?
    trap 'exit 130' INT
    
    if [ $exit_code -eq 0 ]; then
        # The check runs every time: a resumed run may install another desktop
        if [ "$module" != "05-verify-desktop.sh" ]; then echo "$module" >> "$STATE_FILE"; fi
        success "Module $module completed."
        if [[ "$module" == 04* ]]; then
            detect_target_user
            select_ly_session "$SESSION" "$LY_SESSIONS_BEFORE"
        fi
        LOG_DONE=$(wc -l < "$TEMP_LOG_FILE")
    elif [ $exit_code -eq 130 ]; then
        interrupted
    else
        write_log "FATAL" "Module $module failed with exit code $exit_code"
        # Something is missing from the desktop: install it again next time, not only check again.
        if [ "$module" == "05-verify-desktop.sh" ]; then sed -i '/^04/d' "$STATE_FILE"; fi
        error "Module execution failed."
        log "$RESUME_HINT"
        exit 1
    fi
done

# ------------------------------------------------------------------------------
# Final Cleanup
# ------------------------------------------------------------------------------
section "Completion" "System Cleanup"

log "Cleaning Pacman/Yay cache..."
# Left by interrupted downloads. First, because "pacman -Sc" prints an error for each of them.
for dir in /var/cache/pacman/pkg/download-*/; do
    if [ -d "$dir" ]; then
        echo "Found residual directory: $dir, cleaning up..."
        rm -rf "$dir"
    fi
done

exe pacman -Sc --noconfirm

detect_target_user

rm -f "$VERIFY_LIST"

if command -v grub-mkconfig >/dev/null && [ -d /boot/grub ]; then
    log "Regenerating final GRUB configuration..."
    # Always in English, so that the menu is the same from a TTY, from a desktop and after a rollback.
    # The titles follow LANGUAGE and LC_ALL, the messages of GRUB itself follow LANG.
    if ! exe env LANGUAGE=en_US.UTF-8 LC_ALL=C.UTF-8 LANG=en_US.UTF-8 grub-mkconfig -o /boot/grub/grub.cfg; then
        error "GRUB configuration could not be regenerated. Fix the problem above first."
        log "$RESUME_HINT"
        exit 1
    fi
fi

# --- Completion ---
clear
show_banner
echo -e "${H_GREEN}╔══════════════════════════════════════════════════════╗${NC}"
echo -e "${H_GREEN}║               INSTALLATION  COMPLETE                 ║${NC}"
echo -e "${H_GREEN}╚══════════════════════════════════════════════════════╝${NC}"
echo ""

if [ -f "$STATE_FILE" ]; then rm "$STATE_FILE"; fi

log "Archiving log..."
FINAL_LOG="$HOME_DIR/Documents/log-shorin-arch-setup.txt"
as_user mkdir -p "$HOME_DIR/Documents"

ISSUES=$(sed -nE 's/^\[[^]]*\] \[(WARN|ERROR)\] /   - /p' "$TEMP_LOG_FILE" | awk '!seen[$0]++')
REBOOT_DELAY=10
if [ -n "$ISSUES" ]; then
    REBOOT_DELAY=60
    echo -e "   ${WARN} ${H_YELLOW}These messages need your attention:${NC}"
    echo "$ISSUES"
    echo ""
fi
if as_user cp -f "$TEMP_LOG_FILE" "$FINAL_LOG"; then
    echo -e "   ${H_BLUE}●${NC} Log Saved     : ${BOLD}$FINAL_LOG${NC}"
    rm -f "$TEMP_LOG_FILE"
else
    echo -e "   ${WARN} ${H_YELLOW}The log could not be saved. It stays in $TEMP_LOG_FILE until the reboot.${NC}"
fi

echo ""
echo -e "${H_YELLOW}>>> System requires a REBOOT.${NC}"

while read -r -t 0; do read -r; done

for ((i = REBOOT_DELAY; i > 0; i--)); do
    echo -ne "\r   ${DIM}Auto-rebooting in ${i}s... (Press Enter to reboot now, 'n' to cancel) ${NC}"
    
    if IFS= read -r -s -t 1 -n 1 input; then
        case "$input" in
            [Nn])
                echo -e "\n\n   ${H_BLUE}>>> Reboot cancelled.${NC}"
                exit 0 ;;
            "") break ;;
        esac
        # Any other key: ignored, it does not shorten the countdown either
        i=$((i + 1))
    fi
done

echo -e "\n\n   ${H_GREEN}>>> Rebooting...${NC}"
systemctl reboot
