#!/bin/bash
# 04e-illogical-impulse-end4-quickshell.sh

# 1. 引用工具库
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PARENT_DIR="$(dirname "$SCRIPT_DIR")"
if [ -f "$SCRIPT_DIR/00-utils.sh" ]; then
    source "$SCRIPT_DIR/00-utils.sh"
else
    echo "Error: 00-utils.sh not found."
    exit 1
fi
log "installing Illogical Impulse End4 (Quickshell)..."

rm -f "$VERIFY_LIST"
# 上游安装器允许忽略失败的步骤，所以由 05-verify 再确认桌面的核心确实装上了
echo "hyprland quickshell" >> "$VERIFY_LIST"

# ==============================================================================
#  Identify User & DM Check
# ==============================================================================
log "Identifying user..."
detect_target_user
info_kv "Target" "$TARGET_USER"

# --- Temporary Sudo Privileges ---
log "Granting temporary sudo privileges..."
grant_temp_sudo
# 上游用 yay --sudoloop，它会反复运行 sudo -v。sudo -v 默认要求用户的所有 sudo 规则都免密，
# 而 wheel 组的规则需要密码，所以这里放宽成有一条免密规则即可，否则安装会停在密码提示上。
echo "Defaults:$TARGET_USER verifypw=any" >> "$SUDO_TEMP_FILE"

# DM Check
check_dm_conflict

log "Target user for End4 installation: $TARGET_USER"
# ==============================================================================
#  keep the previous desktop working if the installation fails
# ==============================================================================
END4_DIR="$HOME_DIR/.cache/dots-hyprland"
END4_BACKUP_DIR="$HOME_DIR/shorin-backup-$(date +%Y-%m-%d_%H-%M-%S)"
PKGS_BEFORE=""
CONFIGS_REPLACED=false

# 备份 End4 会换掉的配置，内容以刚下载的 dots 目录为准。不用上游的备份：它会漏掉指向目录的软链接，随后又把
# 链接指向的目录里多余的文件删掉。
backup_configs() {
    local names name
    # ~/.config 里上游会整个替换这些目录，~/.local/share 里只覆盖同名的文件
    mapfile -t names < <(cd "$END4_DIR/dots" && find .config -mindepth 1 -maxdepth 1 && find .local/share -type f)
    [[ ${#names[@]} -gt 0 ]] || return 1
    # 上游用 cp 写 hyprland.lua，它是软链接时会改到链接指向的文件，所以另存一份内容
    names+=(.config/hypr/hyprland.lua)
    for name in "${names[@]}"; do
        [[ -e "$HOME_DIR/$name" ]] || continue
        if [[ -d "$HOME_DIR/$name" ]]; then
            as_user rsync -a --mkpath "$HOME_DIR/$name/" "$END4_BACKUP_DIR/$name/" || return 1
        else
            as_user rsync -aL --mkpath "$HOME_DIR/$name" "$END4_BACKUP_DIR/$name" || return 1
        fi
    done
}

# 安装没有完成就停下时，把换掉的配置和卸载掉的包恢复原样
restore_previous_desktop() {
    local saved name version file names gone files=() lost=()
    
    if [[ "$CONFIGS_REPLACED" == true && -d "$END4_BACKUP_DIR" ]]; then
        log "Restoring your previous configs..."
        for saved in "$END4_BACKUP_DIR"/.config/*; do
            name=".config/${saved##*/}"
            if [[ -d "$saved" ]]; then
                as_user rsync -ac --delete "$saved/" "$HOME_DIR/$name/"
            elif [[ -e "$saved" ]]; then
                # 和上游一样用 cp，目标是软链接时写进它指向的文件
                as_user cp -p "$saved" "$HOME_DIR/$name"
            fi
        done
        [[ ! -d "$END4_BACKUP_DIR/.local/share" ]] || as_user rsync -ac "$END4_BACKUP_DIR/.local/share/" "$HOME_DIR/.local/share/"
    fi
    
    # 上游一开始就卸载 quickshell-git、hyprland-git 等包，之后才安装自己的。用缓存里的包装回去，不需要网络。
    wait_for_pacman
    mapfile -t names < <(awk '{print $1}' <<< "$PKGS_BEFORE")
    mapfile -t gone < <(pacman -T "${names[@]}")
    for name in "${gone[@]}"; do
        version=$(awk -v name="$name" '$1 == name {print $2}' <<< "$PKGS_BEFORE")
        file=$(find /var/cache/pacman/pkg "$HOME_DIR/.cache/yay" "$HOME_DIR/.cache/paru/clone" -maxdepth 2 \
            -name "$name-$version-*.pkg.tar.*" ! -name '*.sig' -print -quit 2>/dev/null)
        if [[ -n "$file" ]]; then files+=("$file"); else lost+=("$name"); fi
    done
    if [[ ${#files[@]} -gt 0 ]]; then
        log "Reinstalling the packages of your previous desktop..."
        exe pacman -U --noconfirm --ask 4 "${files[@]}" || mapfile -t lost < <(pacman -T "${gone[@]}")
    fi
    if [[ ${#lost[@]} -gt 0 ]]; then
        warn "Could not reinstall: ${lost[*]}. Your previous desktop may need them. To install them, run: yay -S ${lost[*]}"
    fi
}

# grant_temp_sudo 也绑了 EXIT，所以这里要一起撤销免密规则。恢复到一半时不能再被 Ctrl+C 打断。
cleanup() {
    trap '' INT
    rm -f "$SUDO_TEMP_FILE"
    [[ -z "$PKGS_BEFORE" ]] || restore_previous_desktop
}
trap cleanup EXIT

# ==============================================================================
#  install
# ==============================================================================
section "Desktop" "illogical-impulse"
# 下载并执行安装脚本
INSTALLER_SCRIPT="/tmp/end4_install.sh"
II_URL="https://ii.clsty.link/get"

log "Downloading Illogical Impulse installer wrapper..."
# 旧版安装器中断后留下的文件属于目标用户，fs.protected_regular 不允许 root 在 /tmp 里覆盖它，所以先删除
rm -f "$INSTALLER_SCRIPT"
# 这个文件只有几 KB。不设时限的话，连不上时 curl 要等几分钟，期间没有任何输出，看起来像卡死了
if curl -fsSL --max-time 30 "$II_URL" -o "$INSTALLER_SCRIPT"; then
    
    # 从这里开始会改动系统。安装完成之前退出，都由 cleanup 恢复原来的桌面。
    PKGS_BEFORE=$(pacman -Q)
    
    # 其他桌面留下的包可能和 End4 的冲突，而上游用 --noconfirm 安装，遇到冲突就失败，所以先换掉。
    # install_desktop_pkgs 在同一次事务里替换，下载失败时旧包还在。
    for pkg in adw-gtk-theme ttf-material-symbols-variable; do
        if [[ "$(pacman -Qq "$pkg" 2>/dev/null)" == "$pkg" ]]; then
            log "Replacing $pkg with $pkg-git..."
            install_desktop_pkgs "$pkg-git"
        fi
    done
    # quickshell 由上游用 makepkg 编译，没法在同一次事务里换，只能先卸载。上游自己会卸载 quickshell-git。
    if [[ "$(pacman -Qq quickshell 2>/dev/null)" == "quickshell" ]]; then
        log "Removing quickshell, End4 builds its own version..."
        # 先确认缓存里有这个包，安装失败时要用它装回去
        if ! exe pacman -Sw --noconfirm quickshell || ! exe pacman -Rdd --noconfirm quickshell; then
            error "Failed to remove quickshell."
            exit 1
        fi
    fi
    
    log "Executing End4 installer as user ($TARGET_USER)..."
    log "NOTE: The installer runs unattended. If a step fails, press Enter to retry it, or type e to exit. You may have to type e twice."
    log "NOTE: If you pressed Ctrl+C, always type e. A retry is undone at the end, even if it succeeds."
    
    # 上游要用 gsettings 写字体和深色模式，还要启用 ydotool 用户服务，都需要目标用户的会话总线。
    # 从 root 运行时没有这条总线，gsettings 只打印警告就结束，设置不会保存，所以先启动目标用户的 systemd 实例。
    TARGET_UID=$(id -u "$TARGET_USER")
    exe systemctl start "user@$TARGET_UID.service"
    
    END4_ENV=(
        XDG_RUNTIME_DIR="/run/user/$TARGET_UID"
        DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$TARGET_UID/bus"
        # Python 虚拟环境已经存在时直接重建，否则 uv 会停下来问，--force 管不到它
        UV_VENV_CLEAR=1
    )
    end4_failed() {
        error "End4 installation failed. Run the installer again to retry."
        exit 1
    }
    
    # 上游的安装分两次运行：下载和编译最容易失败，全部装好以后才备份并替换用户的配置。
    # 第一次由在线脚本下载 dots-hyprland，再运行其中的 ./setup install，-- 后面是传给它的参数：
    #   --force           不逐条询问
    #   --skip-sysupdate  跳过 pacman -Syu（它没有 --noconfirm），install.sh 开头已经更新过系统
    #   --skip-plasmaintg 不装 plasma-browser-integration；上游询问时默认不装，--force 却会装上
    #   --skip-allsetups、--skip-allfiles 只装软件包
    as_user env -C "$HOME_DIR" "${END4_ENV[@]}" bash "$INSTALLER_SCRIPT" "$END4_DIR" -- \
        --force --skip-sysupdate --skip-plasmaintg --skip-allsetups --skip-allfiles || end4_failed
    rm -f "$INSTALLER_SCRIPT"
    # 上游出错时用户可以选「忽略并继续」，所以再确认桌面的核心确实装上了
    pacman -T hyprland quickshell || end4_failed
    
    log "Backing up the configs that End4 replaces..."
    if ! backup_configs; then
        error "Failed to back up your configs to $END4_BACKUP_DIR. They were not changed."
        exit 1
    fi
    if [[ -d "$END4_BACKUP_DIR" ]]; then
        log "Your previous files were saved to $END4_BACKUP_DIR"
    fi
    
    CONFIGS_REPLACED=true
    as_user env -C "$END4_DIR" "${END4_ENV[@]}" ./setup install \
        --force --skip-allgreeting --skip-alldeps --skip-backup || end4_failed
    PKGS_BEFORE=""
    # iNiR、DMS 会挂到 Hyprland 的会话上，登录后和 End4 的面板同时启动。niri 会话里的保留。
    as_user rm -f "$HOME_DIR"/.config/systemd/user/hyprland-session.target.wants/{inir,dms}.service
    success "Illogical Impulse End4 installed successfully."
else
    error "Failed to download installer script from $II_URL."
    exit 1
fi

# ==============================================================================
#  language & input method
# ==============================================================================
section "Config" "language & input method"

# 用户已经配置过 fcitx5 时不覆盖
if [ ! -f "$HOME_DIR/.config/fcitx5/profile" ]; then
    chown -R "$TARGET_USER:" "$PARENT_DIR/quickshell-dotfiles"
    force_copy "$PARENT_DIR/quickshell-dotfiles/." "$HOME_DIR/"
fi

# custom 目录是上游留给用户的，更新时不会覆盖。Hyprland 不处理 XDG 自启动，所以在这里启动 fcitx5。
HYPR_CUSTOM_EXECS="$HOME_DIR/.config/hypr/custom/execs.lua"
if ! grep -qs "fcitx5" "$HYPR_CUSTOM_EXECS"; then
    log "Writing language and fcitx5 settings to $HYPR_CUSTOM_EXECS..."
    # 从面板启动的程序继承 Hyprland 的环境变量。文件选择窗口等由 D-Bus 或 systemd 启动的程序不继承，
    # 语言变量的第三个参数 true 让 Hyprland 也交给它们。
    as_user tee -a "$HYPR_CUSTOM_EXECS" >/dev/null <<'EOT'

-- 语言
hl.env("LANG", "zh_CN.UTF-8", true)
hl.env("LANGUAGE", "zh_CN:en", true)

-- fcitx5
hl.env("XMODIFIERS", "@im=fcitx")
hl.env("QT_IM_MODULES", "wayland;fcitx")
hl.env("QT_IM_MODULE", "fcitx")
hl.env("SDL_IM_MODULE", "fcitx")
hl.on("hyprland.start", function()
    hl.exec_cmd("fcitx5 -d")
end)
EOT
fi

# === 隐藏多余的 Desktop 图标 ===
section "Config" "Hiding useless .desktop files"
log "Hiding useless .desktop files"
run_hide_desktop_file

# ==============================================================================
#  autologin
# ==============================================================================
section "Config" "Display Manager"

if [ "$SKIP_DM" = true ]; then
    log "Display Manager setup skipped (Conflict found or user opted out)."
else
    
    setup_ly
fi

log "Module 04e (End4) completed."
