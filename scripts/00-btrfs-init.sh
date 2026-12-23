#!/bin/bash

# ==============================================================================
# 00-btrfs-init.sh - Pre-install Snapshot Safety Net (Root & Home)
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PARENT_DIR="$(dirname "$SCRIPT_DIR")"
source "$SCRIPT_DIR/00-utils.sh"

check_root

# GRUB 可能装在 ESP 里（archinstall --boot-directory=/efi），此时 /boot/grub 不存在，
# 所有硬编码该路径的操作都会落空。这是安装流程的第一个模块，在这里统一处理一次。
# 【位置要紧】必须在下面的 Btrfs 提前退出之前——非 Btrfs 的系统同样需要这个软链接。
ensure_grub_dir_link

section "Phase 0" "System Snapshot Initialization"

# ------------------------------------------------------------------------------
# 0. Early Exit Check
# ------------------------------------------------------------------------------
log "Checking Root filesystem..."
ROOT_FSTYPE=$(findmnt -n -o FSTYPE /)

if [ "$ROOT_FSTYPE" != "btrfs" ]; then
    log "Root filesystem is not Btrfs ($ROOT_FSTYPE detected)."
    log "Skipping Btrfs snapshot initialization entirely."
    exit 0
fi

log "Root is Btrfs. Proceeding with pristine Snapshot Safety Net setup..."

# ------------------------------------------------------------------------------
# 1. Configure Root (/) & Home (/home)
# ------------------------------------------------------------------------------
# 【极致纯净】这里只装 snapper！不装任何多余工具
log "Installing Snapper..."
if ! exe pacman -S --noconfirm --needed snapper; then
    error "Failed to install snapper. Without it there is no snapshot to roll back to."
    exit 1
fi

# 用法: init_snapper_config <配置名> <挂载点>
init_snapper_config() {
    local name="$1"
    local target="$2"
    local snap_dir="${target%/}/.snapshots"
    local own_subvol=false created=false

    if snapper list-configs | grep -q "^$name "; then
        log "Config '$name' already exists."
        return 0
    fi

    # create-config 要自己创建 .snapshots 子卷，这个路径必须是空的。里面可能是用户已有的快照，
    # 所以只用 rmdir，有内容就停下来，不能 rm -rf。
    if mountpoint -q "$snap_dir"; then
        # 分区时已经为快照单独建了子卷（例如 @snapshots）并写在 fstab 里。先卸载，建好配置再挂回来。
        # 不挂回来的话，重启后 fstab 会把它盖在新建的子卷上面，这次建的快照就找不到了。
        own_subvol=true
        exe umount "$snap_dir" || return 1
    fi
    if [ -d "$snap_dir" ] && ! exe rmdir "$snap_dir"; then
        error "$snap_dir is not empty and no Snapper config uses it. Move it away, then run the installer again."
    elif exe snapper -c "$name" create-config "$target"; then
        created=true
    fi
    if [ "$created" = false ]; then
        # 把用户自己的快照子卷挂回去
        if [ "$own_subvol" = true ]; then exe mkdir -p "$snap_dir" && exe mount "$snap_dir"; fi
        return 1
    fi
    if [ "$own_subvol" = true ]; then
        exe btrfs subvolume delete "$snap_dir" && exe mkdir "$snap_dir" && exe mount "$snap_dir" \
        && exe chmod 750 "$snap_dir" || return 1
    fi
    success "Config '$name' created."

    exe systemctl enable snapper-cleanup.timer snapper-timeline.timer
    exe snapper -c "$name" set-config ALLOW_GROUPS="wheel" TIMELINE_CREATE="yes" TIMELINE_CLEANUP="yes" NUMBER_LIMIT="10" NUMBER_MIN_AGE="0" NUMBER_LIMIT_IMPORTANT="5" TIMELINE_LIMIT_HOURLY="3" TIMELINE_LIMIT_DAILY="0" TIMELINE_LIMIT_WEEKLY="0" TIMELINE_LIMIT_MONTHLY="0" TIMELINE_LIMIT_YEARLY="0"
}

log "Configuring Snapper for Root..."
if ! init_snapper_config root /; then
    error "Snapper could not be configured for /. Without it there is no snapshot to roll back to."
    exit 1
fi

if findmnt -n -o FSTYPE /home | grep -q "btrfs"; then
    log "Configuring Snapper for Home..."
    init_snapper_config home /home || warn "Snapper could not be configured for /home. A rollback will not restore /home."
fi

# ------------------------------------------------------------------------------
# 2. GRUB Boot Memory & Btrfs Environment Block
# ------------------------------------------------------------------------------
section "Safety Net" "GRUB Btrfs Environment Block"

if [ -f "/etc/default/grub" ] && [ -d /boot/grub ] && command -v grub-mkconfig >/dev/null 2>&1; then
    UKI_ENABLED=false
    if grep -qsE '^[[:space:]]*[[:alnum:]_]+_uki[[:space:]]*=' /etc/mkinitcpio.d/*.preset 2>/dev/null ||
    grep -qsE '^[[:space:]]*layout[[:space:]]*=[[:space:]]*uki([[:space:]]|$)' /etc/kernel/install.conf 2>/dev/null; then
        UKI_ENABLED=true
    fi
    
    # Btrfs 不像 FAT 那样能被 GRUB 就地写入，必须先写一次 grubenv，
    # 让 grubenv 里预留出环境块（env_block），savedefault 才能真正落盘。
    # grub-set-default 0 顺带把默认项设为菜单第一项，和 GRUB_DEFAULT=saved 配套。
    # 若 /boot/grub 不在 Btrfs 上（例如 ESP 挂在 /boot），GRUB 本就能直接写，无需处理。
    CAN_SAVE_DEFAULT=true
    GRUB_DIR_FSTYPE=$(findmnt -n -o FSTYPE -T /boot/grub 2>/dev/null)

    if [ "$GRUB_DIR_FSTYPE" == "btrfs" ] && command -v grub-editenv >/dev/null 2>&1; then
        log "Initializing Btrfs GRUB environment block..."
        exe grub-set-default 0
        
        if grub-editenv - list 2>/dev/null | grep -q "^env_block="; then
            success "Environment block reserved. GRUB savedefault is functional."
        else
            # Btrfs 在 LUKS、LVM 或 RAID 上时 GRUB 不预留，开了 savedefault 每次启动都会报错
            CAN_SAVE_DEFAULT=false
        fi
    fi
    
    if [ "$UKI_ENABLED" = true ]; then
        log "UKI configuration detected. Skipping GRUB savedefault configuration."
    elif [ "$CAN_SAVE_DEFAULT" = false ]; then
        log "GRUB cannot write to this disk layout. Skipping GRUB savedefault configuration."
        # 以前的安装器会在这种布局上打开它
        sed -i 's/^GRUB_SAVEDEFAULT=true/#&/' /etc/default/grub
    else
        log "Enabling GRUB boot entry memory (savedefault)..."
        sed -i 's/^GRUB_DEFAULT=.*/GRUB_DEFAULT=saved/' /etc/default/grub
        if grep -q "^#*GRUB_SAVEDEFAULT=" /etc/default/grub; then
            sed -i 's/^#*GRUB_SAVEDEFAULT=.*/GRUB_SAVEDEFAULT=true/' /etc/default/grub
        else
            echo "GRUB_SAVEDEFAULT=true" >> /etc/default/grub
        fi
    fi
    
    # 【关键】这里生成的是最干净的、没有快照菜单的 grub.cfg
    log "Regenerating Pristine GRUB Config..."
    exe grub-mkconfig -o /boot/grub/grub.cfg
fi

# ------------------------------------------------------------------------------
# 3. Create Initial Pristine Snapshot
# ------------------------------------------------------------------------------
section "Safety Net" "Creating Pristine Initial Snapshots"

if snapper list-configs | grep -q "root "; then
    if ! snapper -c root list --columns description | grep -q "Before Shorin Setup"; then
        if exe snapper -c root create --description "Before Shorin Setup"; then
            success "Pristine Root snapshot created."
        else
            error "Failed to create Root snapshot."; exit 1
        fi
    fi
fi

if snapper list-configs | grep -q "home "; then
    if ! snapper -c home list --columns description | grep -q "Before Shorin Setup"; then
        if exe snapper -c home create --description "Before Shorin Setup"; then
            success "Pristine Home snapshot created."
        else
            warn "Failed to create Home snapshot. A rollback will not restore /home."
        fi
    fi
fi

# ------------------------------------------------------------------------------
# 4. Deploy Rollback Scripts
# ------------------------------------------------------------------------------
# 同一个脚本装成两个命令，它按自己的文件名决定回到哪个快照
for name in shorin-undochange shorin-de-undochange; do
    exe install -Dm755 "$PARENT_DIR/undochange.sh" "/usr/local/bin/$name"
done

# 这两种布局 btrfs-assistant 不能恢复：/ 直接在顶层子卷上；/home/.snapshots 是单独挂载的子卷，它找不到对应关系
if mountpoint -q /home/.snapshots; then
    warn "/home/.snapshots is mounted separately. shorin-undochange cannot roll back /home with this layout."
fi
if [ "$(findmnt -n -o FSROOT /)" = "/" ]; then
    warn "/ is the top-level Btrfs subvolume. shorin-undochange cannot roll back this layout."
else
    log "Module 00 completed. Pure base system secured."
fi
