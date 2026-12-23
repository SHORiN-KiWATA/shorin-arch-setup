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

# 1. Check Root
if [ "$EUID" -ne 0 ]; then
    echo -e "${RED}Error: Please run as root (sudo $(basename "$0"))${NC}"
    exit 1
fi

# 2. Check Dependencies
if ! command -v snapper &> /dev/null; then
    echo -e "${RED}Error: Snapper is not installed.${NC}"
    exit 1
fi

if ! command -v btrfs-assistant &> /dev/null; then
    echo -e "${RED}Error: btrfs-assistant is not installed.${NC}"
    echo "Install it with 'pacman -S btrfs-assistant', then run this command again."
    exit 1
fi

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
    btrfs_assistant -l | awk -F'\t' -v v="$1" -v s="$2" '$2 == v && $3 == s { print $1 }'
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

# --- Main Execution ---

# 3. Find the Snapshots
PROBLEMS=()
ROOT_UUID=$(findmnt -no UUID /)
ROOT_SUBVOL=$(subvol_of /)
IFS=, read -r ROOT_ID ROOT_DATE < <(find_snapshot root)

if [ -z "$ROOT_ID" ]; then
    echo -e "${RED}Error: There is no snapshot '$TARGET_DESC' of /. Nothing was changed.${NC}"
    exit 1
fi
if [ -z "$ROOT_SUBVOL" ] || [ -z "$(assistant_index "$ROOT_SUBVOL" "$ROOT_ID")" ]; then
    echo -e "${RED}Error: btrfs-assistant cannot restore snapshot $ROOT_ID of / with this subvolume layout. Nothing was changed.${NC}"
    exit 1
fi

HOME_ID=""
if [ "$(stat -c %d /home)" = "$(stat -c %d /)" ]; then
    HOME_STATE="$ROOT_DATE (in the same subvolume as /)"
else
    HOME_SUBVOL=$(subvol_of /home)
    if snapper list-configs | grep -q "^home "; then
        IFS=, read -r HOME_ID HOME_STATE < <(find_snapshot home)
    fi
    if [ -z "$HOME_ID" ] || [ -z "$(assistant_index "$HOME_SUBVOL" "$HOME_ID")" ]; then
        HOME_ID=""
        HOME_STATE="keeps its current files, because it has no snapshot that can be restored"
    fi
fi

# 4. Confirm
echo -e "${YELLOW}>>> System Rollback (Target: '$TARGET_DESC')${NC}"
echo "The computer will return to the following state and then reboot:"
echo -e "  /      ${GREEN}$ROOT_DATE${NC}"
echo -e "  /home  ${GREEN}$HOME_STATE${NC}"
echo "Everything that was changed there after that time will disappear, including installed software, settings and your files."
echo "The current state is not deleted. It is renamed to ${ROOT_SUBVOL}_backup_<time>${HOME_ID:+ and ${HOME_SUBVOL}_backup_<time>}, and you can copy files from there."

if ! read -r -p "Roll back and reboot? [Y/n]: " answer; then
    echo -e "\n${RED}No input. Nothing was changed.${NC}"
    exit 1
fi
if ! [[ "$answer" =~ ^[[:space:]]*([Yy]([Ee][Ss])?)?[[:space:]]*$ ]]; then
    echo "Nothing was changed."
    exit 1
fi

# 5. Rollback Root (Critical)
if ! restore_snapshot / "$ROOT_SUBVOL" "$ROOT_ID"; then
    echo -e "${RED}Failed to restore /. Nothing was changed.${NC}"
    exit 1
fi

# 6. Rollback Home
if [ -n "$HOME_ID" ] && ! restore_snapshot /home "$HOME_SUBVOL" "$HOME_ID"; then
    PROBLEMS+=("/home was not rolled back. It keeps its current files.")
fi

# 7. Reboot
echo -e "${GREEN}System rollback successful.${NC}"
echo "The previous state is in these subvolumes:"
echo "  $(subvol_of /)"
if [ -n "$HOME_ID" ] && [ "$(subvol_of /home)" != "$HOME_SUBVOL" ]; then echo "  $(subvol_of /home)"; fi
echo "To copy files from there after the reboot, run: sudo mount -o subvolid=5 UUID=$ROOT_UUID /mnt"

if [ ${#PROBLEMS[@]} -gt 0 ]; then
    printf "${RED}%s${NC}\n" "${PROBLEMS[@]}"
    read -r -p "Press Enter to reboot..."
else
    read -r -t 30 -p "Rebooting in 30 seconds. Press Enter to reboot now..."
fi
reboot
