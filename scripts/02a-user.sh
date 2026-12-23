#!/bin/bash

# ==============================================================================
# 02a-user.sh - User Account & Environment Setup (Compatible with detect_target_user)
# ==============================================================================

# 1. 加载工具集
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/00-utils.sh"

# 2. 检查 Root 权限
check_root

# ==============================================================================
# Phase 1: 用户识别与账户同步
# ==============================================================================
section "Phase 2A" "User Account Setup"


# 清理缓存
if [ -f "/tmp/shorin_install_user" ]; then
    rm "/tmp/shorin_install_user"
fi
# 调用全局函数，确定目标用户
detect_target_user

# 安全检查：检查系统是否已经拥有这个账户 (无论它是选出来的还是准备新建的)
if id "$TARGET_USER" &>/dev/null; then
    success "Target user '${TARGET_USER}' exists. Proceeding with configuration..."
    SKIP_CREATION=true
else
    # 语境改变：这里不再是发现它不存在，而是明确准备去创建它
    log "Preparing to create new user account: '${H_CYAN}${TARGET_USER}${NC}'..."
    SKIP_CREATION=false
fi

# ==============================================================================
# Phase 2: 账户创建、权限与密码配置
# ==============================================================================
section "Step 2/4" "Account & Privileges"

if [ "$SKIP_CREATION" = true ]; then
    log "Ensuring $TARGET_USER belongs to 'wheel' group..."
    if groups "$TARGET_USER" | grep -q "\bwheel\b"; then
        success "User is already in 'wheel' group."
    else
        log "Adding user to 'wheel' group..."
        exe usermod -aG wheel "$TARGET_USER"
    fi
else
    log "Creating new user '${TARGET_USER}'..."
    # 使用 -m 创建家目录，-G wheel 加入特权组
    if ! exe useradd -m -G wheel -s /bin/bash "$TARGET_USER"; then
        error "Failed to create user '${TARGET_USER}'."
        exit 1
    fi
fi

# L 表示账户锁定，还没有设密码，无法登录。上次运行在设密码之前中断时，账户已经存在，
# 所以这里看密码状态，不看账户是不是刚创建的
while [ "$(passwd -S "$TARGET_USER" | awk '{print $2}')" = "L" ]; do
    log "Setting password for ${TARGET_USER}..."
    echo -e "   ${H_GRAY}--------------------------------------------------${NC}"
    # passwd 必须交互运行
    passwd "$TARGET_USER"
    PASSWORD_STATUS=$?
    echo -e "   ${H_GRAY}--------------------------------------------------${NC}"
    
    if [ $PASSWORD_STATUS -eq 0 ]; then
        success "Password set successfully."
    elif [ -t 0 ]; then
        log "The password was not set. Please try again."
    else
        error "Failed to set password. Script aborted."
        exit 1
    fi
done

# 1. 配置 Sudoers
log "Configuring sudoers access..."

# A. 确保 wheel 组具备基础 sudo 权限 (需要密码)
if grep -q "^# %wheel ALL=(ALL:ALL) ALL" /etc/sudoers; then
    exe sed -i 's/^# %wheel ALL=(ALL:ALL) ALL/%wheel ALL=(ALL:ALL) ALL/' /etc/sudoers
    success "Uncommented %wheel in /etc/sudoers."
    elif grep -q "^%wheel ALL=(ALL:ALL) ALL" /etc/sudoers; then
    success "Sudo access already enabled."
else
    log "Appending %wheel rule to /etc/sudoers..."
    echo "%wheel ALL=(ALL:ALL) ALL" >> /etc/sudoers
    success "Sudo access configured."
fi

# B. 配置免密规则 (pacman, systemctl, sudoedit)
SUDO_CONF_FILE="/etc/sudoers.d/10-shorin-nopasswd"
log "Installing specialized NOPASSWD rules..."

cat << EOF > "$SUDO_CONF_FILE"
# Shorin Setup: Essential tools NOPASSWD for wheel group
%wheel ALL=(ALL:ALL) NOPASSWD: /usr/bin/pacman, /usr/bin/systemctl, /usr/bin/sudoedit
EOF

exe chmod 440 "$SUDO_CONF_FILE"
success "Rules installed to $SUDO_CONF_FILE"

# 2. 配置 Faillock (防止输错密码锁定)
log "Configuring password lockout policy (faillock)..."
FAILLOCK_CONF="/etc/security/faillock.conf"
if [ -f "$FAILLOCK_CONF" ]; then
    exe sed -i 's/^#\?\s*deny\s*=.*/deny = 0/' "$FAILLOCK_CONF"
    success "Account lockout disabled (deny=0)."
fi

# ==============================================================================
# Phase 3: 生成 XDG 用户目录
# ==============================================================================
section "Step 3/4" "User Directories"

exe pacman -S --noconfirm --needed xdg-user-dirs

log "Generating XDG user directories..."
# 获取目标用户最新的家目录路径
REAL_HOME=$(getent passwd "$TARGET_USER" | cut -d: -f6)

# 把家目录里中文名的文件夹换成英文名，用户自己设的位置（例如另一块盘、$HOME/资料/下载）保留。
# 所以不用 --force，只删掉中文名的那几行，xdg-user-dirs-update 会补上默认的英文名。
USER_DIRS="$REAL_HOME/.config/user-dirs.dirs"
if LC_ALL=C grep -qsP '^XDG_[A-Z_]*="\$HOME/[^"/]*[\x80-\xff][^"/]*"' "$USER_DIRS"; then
    BACKUP_FILE="$REAL_HOME/shorin-backup-$(date +%Y-%m-%d_%H-%M-%S)/.config/user-dirs.dirs"
    exe runuser -u "$TARGET_USER" -- install -Dm600 "$USER_DIRS" "$BACKUP_FILE" || exit 1
    log "Your previous folder settings were saved to $BACKUP_FILE"
    exe runuser -u "$TARGET_USER" -- env LC_ALL=C sed -i '/^XDG_[A-Z_]*="\$HOME\/[^"\/]*[\x80-\xff][^"\/]*"/d' "$USER_DIRS"
fi

# 以该用户身份运行更新
if exe runuser -u "$TARGET_USER" -- env LANGUAGE=en_US.UTF-8 LC_ALL=en_US.UTF-8 HOME="$REAL_HOME" xdg-user-dirs-update; then
    success "Directories created in $REAL_HOME."
else
    warn "Failed to generate standard directories."
fi

# ==============================================================================
# Phase 4: 环境配置 (PATH 与 .local/bin)
# ==============================================================================
section "Step 4/4" "Environment Setup"

LOCAL_BIN_PATH="$REAL_HOME/.local/bin"
log "Setting up user executable path: $LOCAL_BIN_PATH"

if exe runuser -u "$TARGET_USER" -- mkdir -p "$LOCAL_BIN_PATH"; then
    success "Directory ready."
else
    error "Failed to create ~/.local/bin"
fi

# 配置全局 PATH
PROFILE_SCRIPT="/etc/profile.d/user_local_bin.sh"
cat << 'EOF' > "$PROFILE_SCRIPT"
# Automatically add ~/.local/bin to PATH if it exists
if [ -d "$HOME/.local/bin" ]; then
    export PATH="$HOME/.local/bin:$PATH"
fi
EOF
exe chmod 644 "$PROFILE_SCRIPT"
success "PATH optimization script installed."

# ==============================================================================
# 完成
# ==============================================================================
hr
success "User setup module for '${TARGET_USER}' completed."
echo ""
