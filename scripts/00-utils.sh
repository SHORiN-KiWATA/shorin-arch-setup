#!/bin/bash

# ==============================================================================
# 00-utils.sh - The "TUI" Visual Engine (v4.0)
# ==============================================================================

# --- 1. 颜色与样式定义 (ANSI) ---
# 注意：这里定义的是字面量字符串，需要 echo -e 来解析
NC='\033[0m'
BOLD='\033[1m'
DIM='\033[2m'
ITALIC='\033[3m'
UNDER='\033[4m'
H_MAGENTA='\033[1;35m'
# 常用高亮色
H_RED='\033[1;31m'
H_GREEN='\033[1;32m'
H_YELLOW='\033[1;33m'
H_BLUE='\033[1;34m'
H_PURPLE='\033[1;35m'
H_CYAN='\033[1;36m'
H_WHITE='\033[1;37m'
H_GRAY='\033[1;90m'

# 背景色 (用于标题栏)
BG_BLUE='\033[44m'
BG_PURPLE='\033[45m'

# 符号定义
TICK="${H_GREEN}✔${NC}"
CROSS="${H_RED}✘${NC}"
INFO="${H_BLUE}ℹ${NC}"
WARN="${H_YELLOW}⚠${NC}"
ARROW="${H_CYAN}➜${NC}"


check_root() {
    if [ "$EUID" -ne 0 ]; then
        echo -e "${H_RED}   $CROSS CRITICAL ERROR: Script must be run as root.${NC}"
        exit 1
    fi
}
check_root

# 语言环境不是 UTF-8 时（例如 LANG 设了但没有生成），pacman 遇到第一个中文文件名就停止解压，
# 后面的文件都没有，却返回 0。
# 错误输出也要比较：只有某个 LC_* 没有生成时，这里仍会输出 UTF-8，另外多一行错误，而 pacman 会整个退回 C。
[ "$(locale charmap 2>&1)" = "UTF-8" ] || export LC_ALL=C.UTF-8

# Ctrl+C 时以 130 退出，install.sh 靠这个退出码判断是用户中断。
# 没有这一行时，只要正在运行的命令自己处理了 SIGINT 再退出，bash 就会接着执行后面的步骤。
# 模块自己的清理函数只绑 EXIT（trap cleanup_sudo EXIT）：绑上 INT 会覆盖这一行，清理完又继续执行。
trap 'exit 130' INT

# ==============================================================================
# detect_target_user - 识别目标用户 (支持 1-based 序号、回车默认、及新建用户)
# ==============================================================================
detect_target_user() {
    # 1. 缓存检查
    if [[ -f "/tmp/shorin_install_user" ]]; then
        TARGET_USER=$(cat "/tmp/shorin_install_user")
        HOME_DIR="/home/$TARGET_USER"
        export TARGET_USER HOME_DIR
        return 0
    fi
    
    log "Detecting system users..."
    
    # 2. 提取系统中所有普通用户 (UID 1000-60000)
    mapfile -t HUMAN_USERS < <(awk -F: '$3 >= 1000 && $3 < 60000 {print $1}' /etc/passwd)
    # 获取 UID 为 1000 的用户（绝大多数系统的主力普通用户）
    local UID_1000_USER
    UID_1000_USER=$(awk -F: '$3 == 1000 {print $1}' /etc/passwd | head -n 1)
    
    # 3. 核心决策逻辑
    if [[ ${#HUMAN_USERS[@]} -gt 0 ]]; then
        echo -e "   ${H_YELLOW}>>> Existing users detected. Select target or create new:${NC}"
        
        local default_user=""
        local default_idx=""
        
        # 遍历用户，生成 1 开始的序号 (先打印已有用户列表)
        for i in "${!HUMAN_USERS[@]}"; do
            local mark=""
            local display_idx=$((i + 1))
            
            # 将 UID 1000 的用户设为默认（如果不存在则回退保留原 SUDO_USER 逻辑）
            if [[ "${HUMAN_USERS[$i]}" == "$UID_1000_USER" ]]; then
                mark="${H_CYAN}*${NC}"
                default_user="${HUMAN_USERS[$i]}"
                default_idx="$display_idx"
                elif [[ -z "$default_user" && "${HUMAN_USERS[$i]}" == "${SUDO_USER:-}" ]]; then
                mark="${H_CYAN}*${NC}"
                default_user="${HUMAN_USERS[$i]}"
                default_idx="$display_idx"
            fi
            
            echo -e "       [${display_idx}] ${mark}${HUMAN_USERS[$i]}"
        done
        
        # 如果既没有 UID 1000 也没有 SUDO_USER 匹配，安全兜底选择列表第一个用户为默认
        if [[ -z "$default_user" ]]; then
            default_user="${HUMAN_USERS[0]}"
            default_idx="1"
        fi
        
        # 将 [0] 选项放在列表的最下面
        echo -e "       [0] ${H_GREEN}Create a NEW user ++${NC}"
        
        while true; do
            echo -ne "   ${H_CYAN}Select user ID [0-${#HUMAN_USERS[@]}] (Default ${default_idx}, 30s timeout): ${NC}"
            
            # 增加 -t 30 实现 30 秒超时机制
            if ! read -t 30 -r idx; then
                # 超时处理
                echo # 补充一个换行符，因为超时不会输入回车
                TARGET_USER="$default_user"
                log "Timeout (30s). Auto-selecting default user: ${H_CYAN}${TARGET_USER}${NC}"
                break
            fi
            
            # 处理直接回车：如果有默认用户，直接采纳
            if [[ -z "$idx" && -n "$default_user" ]]; then
                TARGET_USER="$default_user"
                log "Defaulting to user: ${H_CYAN}${TARGET_USER}${NC}"
                break
            fi
            
            # 验证输入
            if [[ "$idx" == "0" ]]; then
                # 用户选择了创建新账户
                TARGET_USER=""
                break
                elif [[ "$idx" =~ ^[0-9]+$ ]] && [ "$idx" -ge 1 ] && [ "$idx" -le "${#HUMAN_USERS[@]}" ]; then
                TARGET_USER="${HUMAN_USERS[$((idx - 1))]}"
                break
            else
                log "Invalid selection. Please enter a valid number."
            fi
        done
    else
        # 0 个普通用户的情况
        if [[ -n "${SUDO_USER:-}" && "$SUDO_USER" != "root" ]]; then
            TARGET_USER="$SUDO_USER"
        else
            echo -e "   ${H_YELLOW}No standard user found in the system.${NC}"
            TARGET_USER=""
        fi
    fi
    
    # 如果此时 TARGET_USER 为空，说明系统无用户，或者用户手动选择了 [0]
    if [[ -z "$TARGET_USER" ]]; then
        while true; do
            echo -ne "   ${H_GREEN}Please enter a username to CREATE:${NC} "
            read -r NEW_USER
            
            # 基础正则校验：以小写字母开头，只能包含小写字母、数字、破折号和下划线
            if [[ "$NEW_USER" =~ ^[a-z_][a-z0-9_-]*$ ]]; then
                TARGET_USER="$NEW_USER"
                break
            else
                log "Invalid username format. Use lowercase letters, numbers, '-' or '_'."
            fi
        done
    fi
    
    # 4. 最终验证与持久化
    echo "$TARGET_USER" > "/tmp/shorin_install_user"
    HOME_DIR="/home/$TARGET_USER"
    export TARGET_USER HOME_DIR
}

# 日志文件
export TEMP_LOG_FILE="/tmp/log-shorin-arch-setup.txt"
[ ! -f "$TEMP_LOG_FILE" ] && touch "$TEMP_LOG_FILE" && chmod 666 "$TEMP_LOG_FILE"

# --- 2. 基础工具 ---
write_log() {
    # Strip ANSI colors for log file
    local clean_msg=$(echo -e "$2" | sed 's/\x1b\[[0-9;]*m//g')
    echo "[$(date '+%H:%M:%S')] [$1] $clean_msg" >> "$TEMP_LOG_FILE"
}

# --- 3. 视觉组件 (TUI Style) ---

# 绘制分割线
hr() {
    printf "${H_GRAY}%*s${NC}\n" "${COLUMNS:-80}" '' | tr ' ' '─'
}

# 绘制大标题 (Section)
section() {
    local title="$1"
    local subtitle="$2"
    echo ""
    echo -e "${H_PURPLE}╭──────────────────────────────────────────────────────────────────────────────╮${NC}"
    echo -e "${H_PURPLE}│${NC} ${BOLD}${H_WHITE}$title${NC}"
    echo -e "${H_PURPLE}│${NC} ${H_CYAN}$subtitle${NC}"
    echo -e "${H_PURPLE}╰──────────────────────────────────────────────────────────────────────────────╯${NC}"
    write_log "SECTION" "$title - $subtitle"
}

# 绘制键值对信息
info_kv() {
    local key="$1"
    local val="$2"
    local extra="$3"
    printf "   ${H_BLUE}●${NC} %-15s : ${BOLD}%s${NC} ${DIM}%s${NC}\n" "$key" "$val" "$extra"
    write_log "INFO" "$key=$val"
}

# 普通日志
log() {
    echo -e "   $ARROW $1"
    write_log "LOG" "$1"
}

# 成功日志
success() {
    echo -e "   $TICK ${H_GREEN}$1${NC}"
    write_log "SUCCESS" "$1"
}

# 警告日志 (突出显示)
warn() {
    echo -e "   $WARN ${H_YELLOW}${BOLD}WARNING:${NC} ${H_YELLOW}$1${NC}"
    write_log "WARN" "$1"
}

# 错误日志 (非常突出)
error() {
    echo -e ""
    echo -e "${H_RED}   ┏━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━┓${NC}"
    echo -e "${H_RED}   ┃  ERROR: $1${NC}"
    echo -e "${H_RED}   ┗━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━┛${NC}"
    echo -e ""
    write_log "ERROR" "$1"
}

# --- 4. 核心：命令执行器 (Command Exec) ---
exe() {
    local full_command="$*"
    
    # Visual: 显示正在运行的命令
    echo -e "   ${H_GRAY}┌──[ ${H_MAGENTA}EXEC${H_GRAY} ]────────────────────────────────────────────────────${NC}"
    echo -e "   ${H_GRAY}│${NC} ${H_CYAN}$ ${NC}${BOLD}$full_command${NC}"
    
    write_log "EXEC" "$full_command"
    
    # Run the command
    "$@"
    local status=$?
    
    if [ $status -eq 0 ]; then
        echo -e "   ${H_GRAY}└──────────────────────────────────────────────────────── ${H_GREEN}OK${H_GRAY} ─┘${NC}"
    else
        echo -e "   ${H_GRAY}└────────────────────────────────────────────────────── ${H_RED}FAIL${H_GRAY} ─┘${NC}"
        write_log "FAIL" "Exit Code: $status"
        return $status
    fi
}

# 静默执行
exe_silent() {
    "$@" > /dev/null 2>&1
}

# --- 5. 可复用逻辑块 ---

# 主镜像源是不是 MirrorZ。只看第一个启用的 Server，后面几行是备用
uses_mirrorz() {
    grep -m1 -E '^[[:space:]]*Server[[:space:]]*=' /etc/pacman.d/mirrorlist 2>/dev/null | grep -qF 'mirrors.cernet.edu.cn'
}

# 动态选择 Flathub 镜像源 (修复版：使用 echo -e 处理颜色变量)
select_flathub_mirror() {
    # 0. 跟随 Pre-Flight 的选择：主镜像源是 MirrorZ 时，Flathub 也用 MirrorZ，不弹菜单
    #    (flatpak remote-modify 会写入 url-is-set=true，之后不会被 redirect-url 改回官方)
    if uses_mirrorz; then
        log "Main mirrorlist uses MirrorZ. Setting Flathub mirror to MirrorZ (mirrors.cernet.edu.cn)..."
        if exe flatpak remote-modify flathub --url="https://mirrors.cernet.edu.cn/flathub"; then
            success "Mirror updated."
        else
            error "Failed to update mirror."
        fi
        return
    fi

    # 1. 索引数组保证顺序
    local names=(
        "SJTU (Shanghai Jiao Tong)"
        "USTC (Univ of Sci & Tech of China)"
        "Flathub Official"
    )
    
    local urls=(
        "https://mirror.sjtu.edu.cn/flathub"
        "https://mirrors.ustc.edu.cn/flathub"
        "https://dl.flathub.org/repo/"
    )
    
    # 2. 动态计算菜单宽度 (基于无颜色的纯文本)
    local max_len=0
    local title_text="Select Flathub Mirror (60s Timeout)"
    
    max_len=${#title_text}
    
    for name in "${names[@]}"; do
        # 预估显示长度："[x] Name - Recommended"
        local item_len=$((${#name} + 4 + 14))
        if (( item_len > max_len )); then
            max_len=$item_len
        fi
    done
    
    # 菜单总宽度
    local menu_width=$((max_len + 4))
    
    # --- 3. 渲染菜单 (使用 echo -e 确保颜色变量被解析) ---
    echo ""
    
    # 生成横线
    local line_str=""
    printf -v line_str "%*s" "$menu_width" ""
    line_str=${line_str// /─}
    
    # 打印顶部边框
    echo -e "${H_PURPLE}╭${line_str}╮${NC}"
    
    # 打印标题 (计算居中填充)
    local title_padding_len=$(( (menu_width - ${#title_text}) / 2 ))
    local right_padding_len=$((menu_width - ${#title_text} - title_padding_len))
    
    # 生成填充空格
    local t_pad_l=""; printf -v t_pad_l "%*s" "$title_padding_len" ""
    local t_pad_r=""; printf -v t_pad_r "%*s" "$right_padding_len" ""
    
    echo -e "${H_PURPLE}│${NC}${t_pad_l}${BOLD}${title_text}${NC}${t_pad_r}${H_PURPLE}│${NC}"
    
    # 打印中间分隔线
    echo -e "${H_PURPLE}├${line_str}┤${NC}"
    
    # 打印选项
    for i in "${!names[@]}"; do
        local name="${names[$i]}"
        local display_idx=$((i+1))
        
        # 1. 构造用于显示的带颜色字符串
        local color_str=""
        # 2. 构造用于计算长度的无颜色字符串
        local raw_str=""
        
        if [ "$i" -eq 0 ]; then
            raw_str=" [$display_idx] $name - Recommended"
            color_str=" ${H_CYAN}[$display_idx]${NC} ${name} - ${H_GREEN}Recommended${NC}"
        else
            raw_str=" [$display_idx] $name"
            color_str=" ${H_CYAN}[$display_idx]${NC} ${name}"
        fi
        
        # 计算右侧填充空格
        local padding=$((menu_width - ${#raw_str}))
        local pad_str="";
        if [ "$padding" -gt 0 ]; then
            printf -v pad_str "%*s" "$padding" ""
        fi
        
        # 打印：边框 + 内容 + 填充 + 边框
        echo -e "${H_PURPLE}│${NC}${color_str}${pad_str}${H_PURPLE}│${NC}"
    done
    
    # 打印底部边框
    echo -e "${H_PURPLE}╰${line_str}╯${NC}"
    echo ""
    
    # --- 4. 用户交互 ---
    local choice
    # 提示符
    read -t 60 -p "$(echo -e "   ${H_YELLOW}Enter choice [1-${#names[@]}]: ${NC}")" choice
    if [ $? -ne 0 ]; then echo ""; fi
    choice=${choice:-1}
    
    if ! [[ "$choice" =~ ^[0-9]+$ ]] || [ "$choice" -lt 1 ] || [ "$choice" -gt "${#names[@]}" ]; then
        log "Invalid choice or timeout. Defaulting to SJTU..."
        choice=1
    fi
    
    local index=$((choice-1))
    local selected_name="${names[$index]}"
    local selected_url="${urls[$index]}"
    
    log "Setting Flathub mirror to: ${H_GREEN}$selected_name${NC}"
    
    # 执行修改 (仅修改 flathub，不涉及 github)
    if exe flatpak remote-modify flathub --url="$selected_url"; then
        success "Mirror updated."
    else
        error "Failed to update mirror."
    fi
}

# runuser 会保留 root 的环境变量。以 root 登录 TTY 时这两个变量指向 /run/user/0，目标用户打不开，
# gsettings、systemctl --user 会失败，所以去掉。
as_user() {
    runuser -u "$TARGET_USER" -- env -u XDG_RUNTIME_DIR -u DBUS_SESSION_BUS_ADDRESS "$@"
}

# 临时允许目标用户免密使用 sudo，yay 和 makepkg 需要。脚本退出时自动撤销，断电等来不及撤销的情况
# 由 NOTAFTER 兜底，一天后规则失效。先调用 detect_target_user。
# !use_pty：sudo 默认把命令放进单独的伪终端，按 Ctrl+C 时只有这个命令收到，脚本不知道用户要中断。
# env_keep：sudo 默认丢掉代理变量，不保留的话 yay 用 sudo 运行的 pacman 不走用户设置的代理。
# 需要另加规则的脚本，可以在调用之后追加到 "$SUDO_TEMP_FILE"。
grant_temp_sudo() {
    SUDO_TEMP_FILE="/etc/sudoers.d/99_shorin_installer_temp"
    trap 'rm -f "$SUDO_TEMP_FILE"' EXIT
    install -m 440 /dev/stdin "$SUDO_TEMP_FILE" <<EOF
$TARGET_USER ALL=(ALL) NOTAFTER=$(date -u -d '+1 day' +%Y%m%d%H%M%SZ) NOPASSWD: ALL
Defaults!/usr/bin/pacman !use_pty
Defaults env_keep += "http_proxy https_proxy all_proxy no_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY NO_PROXY"
EOF
}

# 用法: system_upgrade [一起安装的包或其他 pacman 参数...]
# 刷新数据库并升级整个系统。失败时返回非零，不退出。
# 升级内核时，pacman 先删掉 /boot 里的旧内核，写完全部的包以后才由钩子放回新内核、生成 initramfs。
# 中途按 Ctrl+C 会跳过或杀掉这些钩子，再升级一次也不会补做，重启后就进不了系统。
# 所以先只下载，这时可以随时中断；写入时用 setsid 让 pacman 收不到 Ctrl+C，写完以后脚本才停下。
system_upgrade() {
    exe pacman -Syuw --noconfirm --needed "$@" || return
    log "Upgrading the system. If you press Ctrl+C now, the installer stops when the upgrade is finished."
    exe setsid -w pacman -Su --noconfirm --needed "$@"
}

# 用法: wait_for_pacman
# 按 Ctrl+C 之后，yay 立即退出，但 pacman 要写完当前的包才停，这期间一直占着数据库锁。
# 等它结束，最多 5 分钟。没有 pacman 在运行时，锁是以前残留的，不等，也不替用户删除。
wait_for_pacman() {
    local i
    for (( i = 0; i < 300; i++ )); do
        [ -e /var/lib/pacman/db.lck ] && pgrep -x pacman >/dev/null || return 0
        [ "$i" -eq 0 ] && log "Waiting for pacman to finish the current package..."
        sleep 1
    done
    warn "pacman is still running after 5 minutes. The next steps may fail."
}

# 用法: finish_interrupted_packages [just_now]
# 装包时按 Ctrl+C、断电或者写入失败，pacman 会跳过全部收尾钩子，例如编译 GSettings、更新图标缓存。这些包已经算装好，
# 续装时钩子不会再运行，有的软件就打不开。所以从 pacman 的日志里找出没有走完的事务，把那次装的包按原版本
# 再装一遍，让钩子运行。装完以后日志里就是走完的，重复运行不会再装。
#   - 不用联网：官方源的包在 pacman 的缓存里，从 AUR 编译的包，日志里有文件路径。
#   - 用 -dd 不检查依赖，因为中断时可能还有依赖没有装上。失败只警告，下次运行再试。
#   - just_now：刚按了 Ctrl+C。pacman 先记 completed 再运行钩子，钩子被 Ctrl+C 杀掉时日志里看不出来，所以一分钟
#     内装完、后面没有再运行过 pacman 的也算。system_upgrade 的 pacman -Su 收不到 Ctrl+C，不算。
#   - 只看最近 30 天的日志。更早的中断，包文件多半已经清掉，每次运行都会警告，却没有办法补做。
finish_interrupted_packages() {
    local name version file names=() files=() missing=() just_now=0
    wait_for_pacman
    if [ "${1:-}" = just_now ] && [ -n "$(find /var/log/pacman.log -mmin -1)" ]; then
        just_now=1
    fi

    while IFS=$'\t' read -r name version file; do
        for file in /var/cache/pacman/pkg/"$name-$version"-*.pkg.tar.* "$file"; do
            if [ -f "$file" ] && [[ "$file" != *.sig ]]; then
                names+=("$name")
                files+=("$file")
                continue 2
            fi
        done
        missing+=("$name")
    done < <(awk -v just_now="$just_now" -v oldest="$(date -d '30 days ago' '+[%FT%T%z]')" '
        FNR == NR { installed[$1] = $2; next }
        $1 < oldest { next }
        $2 == "[PACMAN]" && $3 == "Running" {
            delete last
            protected = /Running .pacman -Su /
            for (i = 4; i <= NF; i++) if ($i ~ /\.pkg\.tar/) { gsub(/\047/, "", $i); paths[$i] }
        }
        $2 != "[ALPM]" { next }
        $3 == "transaction" {
            for (p in now) if ($4 != "completed") left[p] = now[p]
                else { delete left[p]; if (!protected) last[p] = now[p] }
            delete now
        }
        $3 ~ /^(installed|upgraded|reinstalled|downgraded)$/ { version = $NF; gsub(/[()]/, "", version); now[$4] = version }
        END {
            for (p in now) left[p] = now[p]
            if (just_now) for (p in last) left[p] = last[p]
            for (p in left) if (installed[p] == left[p]) {
                path = ""
                for (f in paths) if (index(f, "/" p "-" left[p] "-")) path = f
                print p "\t" left[p] "\t" path
            }
        }' <(pacman -Q) /var/log/pacman.log)

    if [ ${#files[@]} -gt 0 ]; then
        log "The installation of ${#files[@]} package(s) was interrupted. Installing them again to finish their setup. Do not turn off the computer, please wait..."
        setsid -w pacman -Udd --noconfirm "${files[@]}" || missing+=("${names[@]}")
    fi
    if [ ${#missing[@]} -gt 0 ]; then
        warn "The setup of these packages was interrupted and could not be finished: ${missing[*]}. If one of them does not work, install it again."
    fi
}

# 用法: install_desktop_pkgs 包...
# 给桌面脚本用：记入核对清单（05-verify-desktop.sh 会读），只安装还没有满足的，失败就退出。
# 用 pacman -T 判断，因为用户可能装着提供同一个名字的其他版本，例如 niri 的分支版，再装官方版会冲突。
# 先调用 detect_target_user 和 grant_temp_sudo。
VERIFY_LIST="/tmp/shorin_install_verify.list"
install_desktop_pkgs() {
    echo "$*" >> "$VERIFY_LIST"
    local missing
    mapfile -t missing < <(pacman -T "$@")
    if [ ${#missing[@]} -gt 0 ] &&
        ! exe as_user yay -S --noconfirm --ask 4 --needed --answerdiff=None --answerclean=None "${missing[@]}"; then
        error "Package installation failed. Fix the problem above, then run the installer again."
        exit 1
    fi
}

# r14 起由插件提供桌面配置中原有的全部 Thunar 操作。
install_thunar_actions() {
    local requirement='thunar-smart-actions-git>=r14'
    if ! pacman -T "$requirement" >/dev/null; then
        exe as_user yay -S --noconfirm --needed --answerdiff=None --answerclean=None thunar-smart-actions-git || exit 1
    fi
    if ! pacman -T "$requirement" >/dev/null; then
        error "Please update thunar-smart-actions-git to r14 or later."
        exit 1
    fi
    echo thunar-smart-actions-git >> "$VERIFY_LIST"
}

# 用法: install_optional_pkgs 包...
# 给桌面脚本装没有也能用的软件：装不上只警告，不写进核对清单。先一起装，失败了再逐个装，这样一个包
# 装不上不影响其他的。和用户已有的包冲突时不换掉，因为不值得为可选软件删用户的包。
# 先调用 detect_target_user 和 grant_temp_sudo。
install_optional_pkgs() {
    local missing pkg
    local yay_install=(as_user yay -S --noconfirm --needed --answerdiff=None --answerclean=None)
    mapfile -t missing < <(pacman -T "$@")
    [ ${#missing[@]} -gt 0 ] || return 0

    if ! exe "${yay_install[@]}" "${missing[@]}"; then
        for pkg in "${missing[@]}"; do
            pacman -T "$pkg" >/dev/null || exe "${yay_install[@]}" "$pkg"
        done
    fi

    # 直接看还缺哪些，不看 yay 的返回值：只要有一个包名不存在，它就返回失败，而且这一批都不装
    mapfile -t missing < <(pacman -T "${missing[@]}")
    if [ ${#missing[@]} -gt 0 ]; then
        warn "Could not install: ${missing[*]}. To install them later, run: yay -S ${missing[*]}"
    fi
}

# 用法: setup_ai_assistant
# 把 mi 集成进目标用户的 fish，终端里打字直接对话。没有装上 mi 时什么也不做。先调用 detect_target_user。
# 其他软件也有叫 mi 的命令，所以用和 mi-config 装在一起的那一个。还装着改名以前的 litemiyu-bin 时用 litemiyu。
setup_ai_assistant() {
    local program
    if program=$(command -v mi-config); then
        program=$(realpath "$program")
        as_user "${program%-config}" shellhook install --shell fish --replace
    elif command -v litemiyu >/dev/null; then
        as_user litemiyu shellhook install --shell fish --replace
    fi
}

# 用法: disable_panel_services
# 给 niri 桌面脚本用，在软件包装好之后调用，这样装包失败时原来的桌面不变。iNiR 和旧版 DMS 由 niri.service.wants 里的服务启动面板，换掉 niri 的
# 配置不会让它们停下，新桌面会同时出现两个面板。
disable_panel_services() {
    local unit
    for unit in inir.service dms.service; do
        unit="$HOME_DIR/.config/systemd/user/niri.service.wants/$unit"
        if [ -L "$unit" ]; then
            log "Disabling the panel of the previous desktop: $(basename "$unit")"
            exe rm -f "$unit"
        fi
    done
}


hide_desktop_file() {
    local source_file="$1"
    local filename=$(basename "$source_file")
    local user_dir="$HOME_DIR/.local/share/applications"
    local target_file="$user_dir/$filename"
    
    as_user mkdir -p "$user_dir"
    
    if [[ -f "$source_file" ]]; then
        # 用户自己改过的 .desktop 保留，只在里面加 NoDisplay
        [[ -e "$target_file" ]] || cp -v "$source_file" "$target_file"
        # 必须写在 [Desktop Entry] 段里。加到文件末尾时，有 [Desktop Action …] 段的文件会不生效
        sed -i -e '/^NoDisplay=/d' -e '/^\[Desktop Entry\]/a NoDisplay=true' "$target_file"
        chown "$TARGET_USER:" "$target_file"
    fi
}

# 批量执行
run_hide_desktop_file() {
    
    local apps_to_hide=(
        "avahi-discover.desktop"
        "qv4l2.desktop"
        "qvidcap.desktop"
        "bssh.desktop"
        "org.fcitx.Fcitx5.desktop"
        "org.fcitx.fcitx5-migrator.desktop"
        "xgps.desktop"
        "xgpsspeed.desktop"
        "gvim.desktop"
        "kbd-layout-viewer5.desktop"
        "bvnc.desktop"
        "yazi.desktop"
        "btop.desktop"
        "vim.desktop"
        "org.neovim.nvim.desktop"
        "nvtop.desktop"
        "mpv.desktop"
        "org.gnome.Settings.desktop"
        "thunar-settings.desktop"
        "thunar-bulk-rename.desktop"
        "thunar-volman-settings.desktop"
        "clipse-gui.desktop"
        "waypaper.desktop"
        "xfce4-about.desktop"
        "cmake-gui.desktop"
        "assistant.desktop"
        "qdbusviewer.desktop"
        "linguist.desktop"
        "designer.desktop"
        "org.kde.drkonqi.coredump.gui.desktop"
        "org.kde.kwrite.desktop"
        "org.freedesktop.MalcontentControl.desktop"
        "org.gnome.Nautilus.desktop"
        "lstopo.desktop"
    )
    
    echo "正在隐藏不需要的桌面图标..."
    
    # 用一个 for 循环搞定所有调用
    for app in "${apps_to_hide[@]}"; do
        # 「文件」和「设置」是 GNOME 自己的主力程序，在 GNOME 上不隐藏。以前装过别的桌面时，那时隐藏的要恢复
        case "$DESKTOP_ENV $app" in
            "gnome org.gnome.Nautilus.desktop"|"gnome org.gnome.Settings.desktop")
                if [ -f "$HOME_DIR/.local/share/applications/$app" ]; then
                    sed -i '/^NoDisplay=true$/d' "$HOME_DIR/.local/share/applications/$app"
                fi
                continue ;;
        esac
        hide_desktop_file "/usr/share/applications/$app"
    done
    chown -R "$TARGET_USER:" "$HOME_DIR/.local/share/applications"
    
    echo "图标隐藏完成！"
}

# Firefox 中键：自动滚动，不粘贴。策略文件不支持 middlemouse 开头的设置，所以写成系统默认值
configure_firefox_middle_click() {
    local pref_dir="/etc/firefox/defaults/pref"
    exe mkdir -p "$pref_dir"
    cat << 'EOF' > "$pref_dir/shorin-middle-click.js"
// 中键自动滚动，像 Windows 那样；同时关闭中键粘贴。这里只是默认值，about:config 里改过的以用户的为准
pref("general.autoScroll", true);
pref("middlemouse.paste", false);
EOF
    exe chmod 755 "/etc/firefox/defaults" "$pref_dir"
    exe chmod 644 "$pref_dir/shorin-middle-click.js"
}

# 双显卡且有 NVIDIA 时，让 GTK4 软件用 OpenGL 渲染。
# GTK4 默认用 Vulkan，并且选枚举到的第一个设备，双显卡笔记本上通常是 NVIDIA：
# 每次打开 Nautilus 等软件都要先唤醒独显，启动很慢（gitlab.gnome.org/GNOME/gtk/-/issues/6689）。
# environment.d 由 systemd 用户实例读取。Nautilus 由 D-Bus 启动，不看 .desktop 里的 Exec，所以写在这里。
configure_nautilus_user() {
    local env_conf_dir="$HOME_DIR/.config/environment.d"
    local gpus
    gpus=$(lspci -d ::03xx)
    
    if [ "$(wc -l <<<"$gpus")" -gt 1 ] && grep -qi nvidia <<<"$gpus" && [ ! -f "$env_conf_dir/gsk.conf" ]; then
        as_user mkdir -p "$env_conf_dir"
        echo "GSK_RENDERER=gl" | as_user tee "$env_conf_dir/gsk.conf" >/dev/null
        log "检测到双显卡 NVIDIA，已写入 $env_conf_dir/gsk.conf (GSK_RENDERER=gl)"
    fi
}

# force_copy - 以目标用户的身份复制文件，覆盖同名的文件
# 使用方法: force_copy 文件 目标目录
#           force_copy 目录/. 目标目录     （目录写不写 /. 都一样，复制的是里面的内容）
# 会被换掉的文件先备份到家目录下的 shorin-backup-日期_时间，里面保持相对家目录的路径。
# 失败时报错并退出脚本。备份失败时还没有覆盖任何文件。
force_copy() {
    local src="$1"
    local target_dir="${2%/}"
    
    if [[ -z "$src" || -z "$target_dir" ]]; then
        warn "force_copy: Missing arguments"
        return 1
    fi
    
    # rsync 的源目录以 / 结尾时，复制的是里面的内容
    [[ -d "$src" ]] && src="${src%/.}/"
    
    local changed backup_dir backup_to
    backup_dir="$HOME_DIR/shorin-backup-$(date +%Y-%m-%d_%H-%M-%S)"
    backup_to="$backup_dir${target_dir#"$HOME_DIR"}/"
    
    # -K：家目录里指向目录的软链接（例如 ~/.config 放在另一块盘上）保留，写进它指向的目录。
    # rsync 3.5 起要加 --insecure-links，-K 才能写进去。这里以用户自己的身份运行，不会越权。
    # 会被换掉的：内容不同的文件，还有挡在目录位置上的文件或失效的软链接（rsync 输出时以 / 结尾）。
    # 其他 locale 下 rsync 会把中文文件名转义，所以指定 C.UTF-8。
    if ! changed=$(as_user env LC_ALL=C.UTF-8 rsync -8rlcKn --insecure-links --mkpath --existing --out-format=%n "$src" "$target_dir/"); then
        error "Failed to compare $src with $target_dir."
        exit 1
    fi
    
    if [[ -n "$changed" ]]; then
        # 先全部原样备份，再把指向文件的软链接换成文件的内容（-L）。失效的软链接没有内容，保持原样。
        if ! { as_user mkdir -p "$backup_to" &&
            sed 's,/$,,' <<< "$changed" | as_user rsync -lpt --files-from=- "$target_dir/" "$backup_to" &&
            sed '/\/$/d' <<< "$changed" | as_user rsync -Lpt --ignore-missing-args --files-from=- "$target_dir/" "$backup_to"; }; then
            error "Failed to back up your files to $backup_dir. Nothing was overwritten."
            exit 1
        fi
        log "Your previous files were saved to $backup_dir"
    fi
    
    # 目标是指向文件的软链接时，rsync 把链接换成新文件，不改它指向的文件
    if ! exe as_user rsync -rlcK --insecure-links --mkpath "$src" "$target_dir/"; then
        error "Failed to copy $src to $target_dir."
        exit 1
    fi
}


# ==============================================================================
# check_dm_conflict - 检测现有的显示管理器冲突，并让用户选择是否启用新 DM
# ==============================================================================
# 使用方法: check_dm_conflict
# 结果: 设置全局变量 $SKIP_DM (true/false)
check_dm_conflict() {
    export SKIP_DM=false
    local DM_FOUND=""
    local unit
    
    # 看有没有启用，不看有没有安装：上次安装在启用之前失败时，包已经装上，但登录界面并没有配置好。
    # gdm、sddm、lightdm、lxdm、plasmalogin、greetd、lemurs 启用后都有 display-manager.service 这个别名；
    # ly 是 ly@tty1.service 这样的实例，没有别名，单独看。
    for unit in /etc/systemd/system/display-manager.service /etc/systemd/system/*.wants/ly*@*.service; do
        if [ -e "$unit" ]; then
            DM_FOUND=$(basename "$(readlink "$unit")" .service)
            break
        fi
    done
    
    if [ -n "$DM_FOUND" ]; then
        info_kv "Login Screen" "${DM_FOUND%@}" "(already enabled, keeping it)"
        export SKIP_DM=true
    else
        
        if read -t 20 -p "$(echo -e "   ${H_CYAN}Enable Display Manager ? [Y/n] (Default Y): ${NC}")" choice </dev/tty; then
            
            if [[ "$choice" =~ ^[[:space:]]*[Nn](o|O)?[[:space:]]*$ ]]; then
                export SKIP_DM=true
                log "No login screen will be set up. After the reboot, log in on the TTY and start the desktop from there."
            else
                export SKIP_DM=false
            fi
        else
            
            echo " Y (Auto-default)"
            export SKIP_DM=false
        fi
    fi
}

# ==============================================================================
# hide_unstartable_sessions - 从登录界面去掉启动不了的会话
#
# 会话文件用 TryExec 声明它需要的程序，没装就不应该显示，但 ly 不看这一项。
# 例如 hyprland 包自带的 hyprland-uwsm.desktop 需要 uwsm，没有装也会列出来。
# 写进 NoExtract 是因为只删文件的话，下次更新那个包时它又会回来。
# ==============================================================================
hide_unstartable_sessions() {
    local file try_exec
    for file in /usr/share/wayland-sessions/*.desktop /usr/share/xsessions/*.desktop; do
        [ -f "$file" ] || continue
        try_exec=$(sed -n 's/^TryExec=//p' "$file" | head -n 1)
        if [ -n "$try_exec" ] && ! command -v "$try_exec" >/dev/null; then
            log "Hiding login session $(basename "$file" .desktop): it needs $try_exec, which is not installed."
            exe sed -i "/^\[options\]/a # Login session hidden by shorin-arch-setup because $try_exec was missing. To restore it, delete these two lines and reinstall its package.\nNoExtract = ${file#/}" /etc/pacman.conf
            exe rm -f "$file"
        fi
    done
}

# ==============================================================================
# list_ly_sessions - 列出 ly 登录界面里的会话，每行一个，第一行是 0 号
#
# ly 只认编号：先是 shell 和 xinitrc（可以在配置里关掉），后面按读目录的顺序数，所以用不排序的 ls -U。
# ==============================================================================
list_ly_sessions() {
    local dir
    grep -qsE '^shell *= *false' /etc/ly/config.ini || echo shell
    grep -qsE '^xinitrc *= *null' /etc/ly/config.ini || echo xinitrc
    for dir in /usr/share/wayland-sessions /usr/share/xsessions /etc/ly/custom-sessions; do
        ls -U "$dir" 2>/dev/null | sed -n "s|.*\.desktop$|$dir/&|p"
    done
}

# ==============================================================================
# select_ly_session - 让 ly 默认选中刚装好的桌面
#
# 用法: select_ly_session <会话名> <安装之前 list_ly_sessions 的输出>
#   会话名是 /usr/share/wayland-sessions 里的文件名，不带 .desktop，例如 hyprland。
#
# ly 没有「默认会话」这个设置。它选中上次登录的用户和这个用户上次用的会话，没有记录就选最后一个会话，
# 所以要替它写好这份记录。会话记的是编号，装了新桌面以后旧编号可能指向别的会话，
# 所以 ly 早就启用、已经有记录时也要重写。
#   - 目标用户换成新装的桌面，其他用户仍然用原来的会话，编号按安装前后的列表换算。
#   - 用户要和 ly 一样按 passwd 的顺序全部写上。第一行是上次登录的用户在里面排第几，
#     少写了人，ly 以后就记不住上次登录的用户和会话。
#   - 编号不对时，ly 只是默认选中别的会话，仍然能登录。
# ==============================================================================
select_ly_session() {
    local record
    # 用别的登录管理器，或者没有登录界面
    compgen -G '/etc/systemd/system/*.wants/ly*@*.service' >/dev/null || return 0

    hide_unstartable_sessions

    record=$(awk -F: -v target="$TARGET_USER" -v session="/usr/share/wayland-sessions/$1.desktop" '
        FILENAME == ARGV[1] { before[FNR - 1] = $0; next }
        FILENAME == ARGV[2] { now[$0] = FNR - 1; next }
        FILENAME == ARGV[3] { if (FNR > 1 && $2 ~ /^[0-9]+$/) saved[$1] = $2; next }
        !(session in now) { exit }
        $3 == 0 || ($3 >= 1000 && $3 <= 60513) {
            number = now[session]
            if ($1 == target) last = n + 0
            else if ($1 in saved) number = (before[saved[$1]] in now) ? now[before[saved[$1]]] : saved[$1]
            list = list $1 ":" number "\n"
            n++
        }
        END { if (last != "") printf "%d\n%s", last, list }
    ' <(echo "$2") <(list_ly_sessions) <(cat /etc/ly/save.txt 2>/dev/null) <(getent passwd))
    if [ -z "$record" ]; then
        warn "Could not select '$1' on the login screen. If another desktop is selected there, change it with the arrow keys."
        return 0
    fi
    log "Selecting '$1' on the login screen..."
    echo "$record" > /etc/ly/save.txt
    # 旧版 ly 的记录。有它在，ly 就不看 save.txt
    rm -f /etc/ly/save.ini
}

# ==============================================================================
# setup_ly - 安装并启用 ly 显示管理器
#
# 默认选中哪个会话由 install.sh 在桌面装好之后设置，见 select_ly_session。
# ==============================================================================
setup_ly() {
    log "Installing ly display manager..."
    if ! exe pacman -S --noconfirm --needed ly; then
        error "Failed to install the ly display manager."
        exit 1
    fi

    # 启用服务
    log "Enabling ly service..."
    if ! exe systemctl enable ly@tty1; then
        error "Failed to enable the ly display manager."
        exit 1
    fi

    success "ly display manager has been successfully configured!"
}

# ==============================================================================
# ensure_grub_dir_link - GRUB 装在 ESP 里时，把 /boot/grub 软链过去
#
# 【问题】archinstall 在「无独立 /boot 分区 + ESP 挂在 /boot 以外（如 /efi）」时，
# 会给 grub-install 传 --boot-directory=$ESP（见 archinstall/lib/installer.py：
# boot_partition.mountpoint != /boot 时追加该参数）。结果是模块 / grub.cfg /
# grubenv 全部落在 $ESP/grub，而 /boot/grub 根本不存在。
# 此时所有硬编码 /boot/grub 的操作都会落空——不只是本仓库的 grub-mkconfig 和
# grub-editenv，还有 grub-btrfs、minegrub 这些我们改不了的第三方脚本。
#
# 【解法】只在 /boot/grub 完全不存在时建立软链接。纯增量操作：只往空位置放一个
# 软链接，不移动、不删除、不覆盖任何已有的东西。
#   - 方向不可逆：FAT 不支持符号链接，只能 /boot/grub -> $ESP/grub
#   - 必须链目录而非文件：这些工具都是「写 .new 再 rename」的模式，
#     文件级软链接会被 rename 直接替换掉，链一次坏一次
#   - 判据用平台模块目录（*/normal.mod）而不是 grub.cfg：只有 grub-install 会写
#     模块目录，那才是 GRUB $prefix 的定义；grub.cfg 谁都能生成，正是它有欺骗性
#   - /boot/grub 无任何软件包声明所有权（pacman -Qo 为空，grub 包不往 /boot 装
#     任何文件，也没有引用它的 hook），放软链接不会被升级冲掉
#
# 永远返回 0：这是一个尽力而为的修正，不改变调用方的控制流。
# ==============================================================================
ensure_grub_dir_link() {
    command -v grub-mkconfig >/dev/null 2>&1 || return 0

    # 在已挂载的 vfat（ESP）里找真正的 GRUB 目录
    local mp real=""
    while read -r mp; do
        [ -n "$mp" ] || continue
        if compgen -G "$mp/grub/*/normal.mod" >/dev/null 2>&1; then
            real="$mp/grub"
            break
        fi
    done < <(findmnt -n -l -o TARGET -t vfat 2>/dev/null)

    # GRUB 不在 ESP 里 = 标准布局，无事可做
    [ -n "$real" ] || return 0

    # /boot/grub 已存在（真目录、软链、甚至悬空软链）→ 一律不碰
    if [ -e "/boot/grub" ] || [ -L "/boot/grub" ]; then
        # 唯一的例外是提醒：它是个没有模块的空壳目录，说明布局其实是错的，
        # 但修它需要删除既有目录，超出本函数的职责，交给人来判断。
        if [ -d "/boot/grub" ] && [ ! -L "/boot/grub" ] \
        && ! compgen -G "/boot/grub/*/normal.mod" >/dev/null 2>&1; then
            warn "GRUB is installed at $real, but /boot/grub already exists as a"
            warn "stale directory. GRUB config changes will NOT take effect."
            warn "Fix manually:  rm -rf /boot/grub && ln -sfn $real /boot/grub"
        fi
        return 0
    fi

    log "GRUB is installed at $real (--boot-directory layout)."
    exe ln -sfn "$real" "/boot/grub"
    success "Linked /boot/grub -> $real"
}