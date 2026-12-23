#!/bin/bash

# ==============================================================================
# undochange.sh - Emergency System Rollback Tool (Btrfs Assistant Edition)
# ==============================================================================
# Usage: shorin-undochange      -> "Before Shorin Setup"
#        shorin-de-undochange   -> "Before Desktop Environments"
# Description: 00-btrfs-init.sh installs this file under both names; the name
#              decides the target. Reverts with btrfs-assistant, which performs
#              a Subvolume Rollback, not just a file diff undo.
# ==============================================================================

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

case "$(basename "$0")" in
    shorin-de-undochange) TARGET_DESC="Before Desktop Environments" ;;
    *)                    TARGET_DESC="Before Shorin Setup" ;;
esac

# For everything that is found before the first change
RESULT="Nothing was changed."
stop() {
    echo -e "${RED}Error: $1${NC}"
    echo "${2:+$2 }$RESULT"
    exit 1
}

# 1. Check Root
[ "$EUID" -eq 0 ] || stop "Please run as root (sudo $(basename "$0"))."

# A terminal of a desktop belongs to the login. Seconds after a logout, systemd kills all that still
# runs there, and a rollback that ends halfway can leave a system that does not start. A scope is
# separate from the login; it is still the same process in the same terminal.
#   - With "bash <(curl ...)" or "curl ... | sudo bash" there is no file that could be started again.
#   - The first systemd-run only tries whether this works, because the system may be damaged.
if grep -q '/user@' /proc/self/cgroup; then
    if [ -f "${BASH_SOURCE[0]}" ] &&
        timeout --foreground 10 systemd-run --quiet --scope sh -c '! grep -q /user@ /proc/self/cgroup' 2> /dev/null; then
        exec systemd-run --quiet --scope bash "$0" "$@"
    fi
    echo -e "${YELLOW}Warning: Do not log out until the computer restarts by itself. A logout would stop the rollback halfway, and the system might not start.${NC}"
fi

# If the terminal is closed, a rollback goes on in the background, so the command could be started
# twice. The log is in RAM: / can be full, and it is only needed until the restart.
LOG="/run/shorin-undochange.log"
exec 9>> "$LOG"
if ! flock -n 9; then
    RESULT="If its terminal was closed, wait. The computer restarts by itself when it is finished."
    stop "A rollback is already running."
fi
# Ctrl+Z would stop this command while it holds the lock. If its terminal were closed then, sudo would
# never continue it, not even at the question below. So this is ignored from here to the end.
trap '' TSTP

# 2. Check Dependencies
command -v snapper &> /dev/null || stop "Snapper is not installed."
command -v btrfs-assistant &> /dev/null ||
    stop "btrfs-assistant is not installed." "Install it with 'sudo pacman -S btrfs-assistant', then run this command again."

# --- Helper Functions ---

# With DISPLAY or WAYLAND_DISPLAY set, btrfs-assistant starts as a GUI program, and sudo keeps them
btrfs_assistant() {
    env -u DISPLAY -u WAYLAND_DISPLAY btrfs-assistant "$@"
}

# Name of the subvolume mounted at $1, for example "@home". Empty for the top-level subvolume.
subvol_of() {
    findmnt -no FSROOT "$1" | sed 's,^/,,'
}

# "number,date" of the newest target snapshot in the Snapper config $1
find_snapshot() {
    snapper --iso --machine-readable csv -c "$1" list --columns number,date,description |
        awk -F, -v desc="$TARGET_DESC" '$3 == desc { found = $1 "," $2 } END { print found }'
}

# btrfs-assistant has its own index for each snapshot
# Args: $1 = subvolume, $2 = snapshot number
assistant_index() {
    btrfs_assistant -l | awk -F'\t' -v v="$1" -v s="$2" -v u="$ROOT_UUID" '$2 == v && $3 == s && $7 == u { print $1 }'
}

# Args: $1 = mount point, $2 = subvolume, $3 = snapshot number
# Returns 1 if the subvolume was not replaced
restore_snapshot() {
    echo -e "${YELLOW}>>> Restoring $1...${NC}"
    btrfs_assistant -r "$(assistant_index "$2" "$3")" && return 0
    
    # It renames the old subvolume first and moves the nested subvolumes last, so a failure can
    # come after the replacement. The mounted subvolume shows its new name then.
    [ "$(subvol_of "$1")" != "$2" ] || return 1
    PROBLEMS+=("$1 was rolled back, but some subvolumes inside it were not moved. They are still in $(subvol_of "$1").")
}

# How the system in the directory $1 starts. Without GRUB, the boot entries name the kernels.
boot_setup() {
    {
        if [ -d /boot/grub ] && [ -x "$1/usr/bin/grub-mkconfig" ]; then
            echo "GRUB"
        else
            echo "kernels: $(sort -u "$1"/usr/lib/modules/*/pkgbase | xargs)"
        fi
        grep -hsE '^[^#]*_uki=' "$1"/etc/mkinitcpio.d/*.preset | sort -u
        awk '$1 !~ /^#/ && $2 ~ "^/(boot|efi)" { print $2 " on " $1 }' "$1/etc/fstab"
    } | paste -sd , | sed 's/,/, /g'
}

# Stops if it is not certain that the snapshot in the directory $1 can boot after the rollback
check_bootable() {
    local before now dir pkgbase
    before=$(boot_setup "$1")
    now=$(boot_setup "")
    [ "$before" = "$now" ] ||
        stop "The boot loader, the kernels or the boot partition were changed after this snapshot.\n  Before: $before\n  Now:    $now" \
            "Change this back, restart to make sure that it works, then run this command again."
    ! grep -q 'subvolid=' /proc/cmdline ||
        stop "The kernel parameters contain subvolid=, which does not fit the restored system." \
            "Use subvol=/$ROOT_SUBVOL instead, restart, then run this command again."

    [ "$KERNEL_OUTSIDE" = true ] || return 0
    for dir in "" "$1"; do
        if [ ! -x "$dir/usr/share/libalpm/scripts/mkinitcpio" ] || ! compgen -G "$dir/usr/lib/modules/*/vmlinuz" > /dev/null; then
            stop "The kernel is not in the root subvolume, and mkinitcpio is not there to install it." "You can copy single files from $1."
        fi
    done
    # Different if kernel-install or another tool puts the kernels somewhere else, or if they are signed
    for pkgbase in /usr/lib/modules/*/pkgbase; do
        cmp -s "${pkgbase%pkgbase}vmlinuz" "/boot/vmlinuz-$(< "$pkgbase")" ||
            stop "/boot/vmlinuz-$(< "$pkgbase") is not the kernel that mkinitcpio installs, so it cannot be rolled back." \
                "You can copy single files from $1."
    done
    [ "$(od -An -tu1 -j4 -N1 /sys/firmware/efi/efivars/SecureBoot-* 2>/dev/null | tr -d ' ')" != 1 ] ||
        stop "Secure Boot is on, and the reinstalled kernel would not be signed." \
            "Turn it off in the firmware settings, then run this command again. Sign the kernel before you turn it on again. If Windows uses BitLocker, have its recovery key ready."
}

# Makes the restored root subvolume bootable. Can be repeated.
# unshare: all mounts below disappear when this ends.
finish_new_root() {
    unshare -m bash -e -s "$ROOT_UUID" "$ROOT_SUBVOL" "$KERNEL_OUTSIDE" <<'EOF'
failed=0
root_dev=$(stat -c %d /)
mount -o "subvol=$2" "UUID=$1" /mnt

# The restored subvolumes have new IDs, and a mount fails if subvolid= does not match subvol=
sed -i -E '/subvol=/ { s/,subvolid=[0-9]+//; s/subvolid=[0-9]+,// }' /mnt/etc/fstab

if [ "$(stat -c %d /boot/grub/ 2>/dev/null)" = "$root_dev" ]; then
    # grub-install updates these modules together with the GRUB program on the ESP or in the boot
    # sector, which is not rolled back. GRUB does not start if their versions differ.
    for dir in /boot/grub/*-efi /boot/grub/*-pc; do
        if [ -d "$dir" ]; then cp -a "$dir/." "/mnt$dir"; fi
    done
    [ "$3" = true ] || exit 0
fi

# Everything outside the root subvolume still belongs to the replaced system
for dir in dev proc sys run; do
    mount --rbind "/$dir" "/mnt/$dir"
done
for dir in boot efi boot/efi; do
    if mountpoint -q "/$dir"; then mount --rbind "/$dir" "/mnt/$dir"; fi
done

if [ "$3" = true ]; then
    echo "Installing the kernel of the restored system..." || true
    # First remove the kernels that were installed after the snapshot, because /boot can be small.
    # Without modules they cannot boot the restored system. If /boot is in the root subvolume, they
    # belong to the previous state and stay there.
    if [ "$(stat -c %d /boot/)" != "$root_dev" ]; then
        cd /
        for pkgbase in usr/lib/modules/*/pkgbase; do
            grep -qxF -f "$pkgbase" /mnt/usr/lib/modules/*/pkgbase || echo "${pkgbase%pkgbase}vmlinuz"
        done | /usr/share/libalpm/scripts/mkinitcpio remove
    fi
    # Same input as from the pacman hook 90-mkinitcpio-install.hook
    chroot /mnt bash -o pipefail -c 'cd / && ls usr/lib/modules/*/vmlinuz | /usr/share/libalpm/scripts/mkinitcpio install' || failed=1
fi
if [ -f /mnt/boot/grub/grub.cfg ]; then
    # In English, like the menu that install.sh creates
    chroot /mnt env LANGUAGE=en_US.UTF-8 LC_ALL=C.UTF-8 LANG=en_US.UTF-8 grub-mkconfig -o /boot/grub/grub.cfg || failed=1
fi
exit $failed
EOF
}

# --- Main Execution ---

# 3. Look at the Running System
PROBLEMS=()
ROOT_UUID=$(findmnt -no UUID /)
ROOT_SUBVOL=$(subvol_of /)
if [ "$(findmnt -no FSTYPE /)" = "overlay" ] || [[ "$ROOT_SUBVOL" =~ (^|/)[0-9]+/snapshot$ ]]; then
    stop "The computer is running a snapshot, not the normal system." \
        "Restart it, choose the normal entry in the boot menu, then run this command again. If the desktop does not start there, press Ctrl+Alt+F3, log in and run it there."
fi

# btrfs-assistant renames the replaced subvolume, and it stays mounted until the restart
REPLACED=false
if [[ "$ROOT_SUBVOL" =~ ^(.+)_backup_[0-9]{4}- ]]; then
    REPLACED=true
    ROOT_SUBVOL="${BASH_REMATCH[1]}"
    RESULT="The last rollback is still not finished. Do not restart the computer before this command has finished it."
fi

KERNEL_OUTSIDE=false
if [ "$(stat -c %d /boot/)" != "$(stat -c %d /)" ] || grep -qsE '^[^#]*_uki=' /etc/mkinitcpio.d/*.preset; then
    KERNEL_OUTSIDE=true
fi

# 4. Find the Snapshots
SNAPSHOT=""
if [ "$REPLACED" = false ]; then
    IFS=, read -r ROOT_ID ROOT_DATE < <(find_snapshot root)
    [ -n "$ROOT_ID" ] || stop "There is no snapshot '$TARGET_DESC' of /." "Run 'sudo snapper -c root list' to see the other snapshots."
    SNAPSHOT="/.snapshots/$ROOT_ID/snapshot"
    if [ -z "$ROOT_SUBVOL" ] || [ -z "$(assistant_index "$ROOT_SUBVOL" "$ROOT_ID")" ]; then
        stop "btrfs-assistant cannot restore snapshot $ROOT_ID of / with this subvolume layout." "You can copy single files from $SNAPSHOT."
    fi
    check_bootable "$SNAPSHOT"
fi

HOME_ID=""
HOME_SUBVOL=$(subvol_of /home)
if [ "$(stat -c %d /home)" = "$(stat -c %d /)" ]; then
    HOME_STATE="${ROOT_DATE:-rolled back} (in the same subvolume as /)"
elif [[ "$HOME_SUBVOL" =~ ^(.+)_backup_[0-9]{4}- ]]; then
    HOME_SUBVOL="${BASH_REMATCH[1]}"
    HOME_STATE="rolled back"
else
    if snapper list-configs | grep -q "^home "; then
        IFS=, read -r HOME_ID HOME_STATE < <(find_snapshot home)
    fi
    if [ -z "$HOME_ID" ] || [ -z "$(assistant_index "$HOME_SUBVOL" "$HOME_ID")" ]; then
        HOME_ID=""
        HOME_STATE="keeps its current files, because it has no snapshot that can be restored"
    elif awk '$2 == "/home" && $4 ~ /subvolid=/ && $4 !~ /subvol=/ { found = 1 } END { exit !found }' "$SNAPSHOT/etc/fstab"; then
        # The restored system would still mount the current subvolume
        HOME_ID=""
        HOME_STATE="keeps its current files, because /etc/fstab mounts it with subvolid= and not with subvol="
    fi
fi

# 5. Confirm
echo -e "${YELLOW}>>> System Rollback (Target: '$TARGET_DESC')${NC}"
[ "$REPLACED" = false ] || echo "The last rollback was not finished. This command finishes it. The messages of the last rollback are in $LOG."
echo "The computer will return to the following state and then reboot:"
echo -e "  /      ${GREEN}${ROOT_DATE:-rolled back}${NC}"
echo -e "  /home  ${GREEN}$HOME_STATE${NC}"
echo "Everything that was changed there after that time will disappear, including installed software, settings and your files."
echo "The current state is not deleted. It is renamed to ${ROOT_SUBVOL}_backup_<time>${HOME_ID:+ and ${HOME_SUBVOL}_backup_<time>}, and you can copy files from there."

if ! read -r -p "Roll back and reboot? [Y/n]: " answer; then
    echo
    stop "No input."
fi
if ! [[ "$answer" =~ ^[[:space:]]*([Yy]([Ee][Ss])?)?[[:space:]]*$ ]]; then
    echo "$RESULT"
    exit 1
fi

# 6. Rollback Root and Make It Bootable
# If this is interrupted, the computer may not start. Running the command again finishes it.
echo -e "${YELLOW}Do not turn off the computer. It restarts by itself when the rollback is finished.${NC}"
echo "If you close this terminal, the rollback goes on, but you cannot see it. If the computer has not restarted after 10 minutes, run this command again."
trap '' INT HUP TERM
# Without a terminal, every command that prints something would fail. tee ignores the signals above
# as well, and goes on with the log when the terminal is gone.
exec > >(exec tee -a --output-error=warn "$LOG") 2>&1
TEE_PID=$!
trap 'exec >&- 2>&-; wait "$TEE_PID"' EXIT
if [ "$REPLACED" = false ] && ! restore_snapshot / "$ROOT_SUBVOL" "$ROOT_ID"; then
    echo -e "${RED}Failed to restore /. Nothing was changed.${NC}"
    exit 1
fi
until finish_new_root; do
    echo -e "${RED}/ was rolled back, but the restored system may not start. Do not restart the computer yet.${NC}"
    echo "Fix the problem shown above in another terminal. For example, free some space in /boot."
    echo "If there are only warnings of mkinitcpio and its images were created, you can answer n to continue without trying again."
    read -r -p "Try again? [Y/n]: " answer || exit 1
    if [[ "$answer" =~ ^[[:space:]]*[Nn] ]]; then
        PROBLEMS+=("The kernel or the boot menu of the restored system could not be installed without errors. It may not start.")
        break
    fi
done

# 7. Rollback Home
if [ -n "$HOME_ID" ] && ! restore_snapshot /home "$HOME_SUBVOL" "$HOME_ID"; then
    PROBLEMS+=("/home was not rolled back. It keeps its current files.")
fi
trap - INT TERM

# 8. Reboot
if [ ${#PROBLEMS[@]} -eq 0 ]; then echo -e "${GREEN}System rollback successful.${NC}"; fi
echo "The previous state is in these subvolumes:"
echo "  $(subvol_of /)"
if [[ "$(subvol_of /home)" =~ _backup_[0-9]{4}- ]]; then echo "  $(subvol_of /home)"; fi
echo "After the reboot, 'sudo mount -o subvolid=5 UUID=$ROOT_UUID /mnt' shows them in /mnt, and you can copy files from there."
echo "They use disk space. To delete one you no longer need, run: sudo btrfs subvolume delete /mnt/<name>"

if [ ${#PROBLEMS[@]} -gt 0 ]; then
    printf "${RED}%s${NC}\n" "${PROBLEMS[@]}"
    # Without a terminal nobody can read this, so do not restart
    read -r -p "Press Enter to reboot..." || exit 1
else
    read -r -t 30 -p "Rebooting in 30 seconds. Press Enter to reboot now..."
fi
reboot
