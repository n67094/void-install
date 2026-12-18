#!/usr/bin/env bash
#
# void-install.sh - dialog based Void Linux installer for a development workstation
#
# C / Python / JS-TS (Node.js) development, reverse engineering and network tools,
# Neovim with its tooling, btop, tilix, XFCE (default) or i3/KDE/GNOME/Sway.
#
# Inspired by arch-install (https://github.com/shagu/arch-install).
# Run it as root from an official Void Linux live ISO:   bash void-install.sh
#
# Details of every command are written to /tmp/void-install.log
# (switch to another tty with Alt+F2 and run: tail -f /tmp/void-install.log)

# --------------------------------------------------------------------------- #
#  Package lists (Void package names). Names that do not exist in the chosen  #
#  repository are detected before installing and reported, then skipped.      #
# --------------------------------------------------------------------------- #
PKG_BASE="base-system linux-headers cryptsetup lvm2 linux-firmware intel-ucode
  sudo bash-completion man-db man-pages less xtools git curl wget rsync vim tmux
  btop ripgrep fd fzf jq tree zip unzip p7zip chrony openssh NetworkManager"

PKG_UEFI="grub-x86_64-efi efibootmgr dosfstools"
PKG_BIOS="grub"

PKG_DEV_C="base-devel gcc clang clang-tools-extra llvm lldb gdb valgrind cmake meson
  ninja pkg-config autoconf automake libtool bear cppcheck universal-ctags
  man-pages-devel man-pages-posix"
PKG_DEV_PY="python3 python3-pip python3-devel python3-virtualenv python3-pipx
  python3-ipython python3-pytest uv ruff"
PKG_DEV_JS="nodejs"
PKG_RE="binutils radare2 rizin binwalk patchelf elfutils hexyl xxd nasm upx yara
  strace ltrace file checksec"
PKG_NET="nmap tcpdump wireshark termshark openbsd-netcat socat iperf3 mtr traceroute
  bind-utils whois ethtool iw iproute2 net-tools aircrack-ng iftop nethogs arp-scan"
PKG_NEOVIM="neovim git gcc make clang clang-tools-extra tree-sitter tree-sitter-cli
  ripgrep nnn nodejs python3 python3-virtualenv universal-ctags unzip curl"

PKG_GUI_COMMON="dbus elogind polkit mesa-dri pipewire wireplumber alsa-pipewire
  NetworkManager network-manager-applet noto-fonts-ttf noto-fonts-emoji
  dejavu-fonts-ttf firefox tilix xdg-utils xdg-user-dirs gvfs pavucontrol"
PKG_X11="xorg-minimal xorg-fonts xf86-input-libinput setxkbmap xclip xsel"
PKG_XFCE="xfce4 xfce4-plugins lightdm lightdm-gtk3-greeter"
PKG_I3="i3 i3status i3lock xss-lock dmenu rofi picom dunst feh arandr brightnessctl
  lxappearance dex lightdm lightdm-gtk3-greeter"
PKG_KDE="kde-plasma kde-baseapps sddm"
PKG_GNOME="gnome gdm"
PKG_SWAY="sway swaybg swaylock swayidle wmenu waybar wl-clipboard
  xorg-server-xwayland dex brightnessctl"
PKG_GUI_DEV="meld ghidra cutter"
PKG_VIRT="qemu edk2-ovmf swtpm"

UGROUPS="wheel audio video input network kvm wireshark plugdev"

# --------------------------------------------------------------------------- #
#  Settings                                                                   #
# --------------------------------------------------------------------------- #
TARGET=/mnt
VG=void
CRYPT_NAME=cryptvoid
LOG=/tmp/void-install.log
KEYFILE=/tmp/void-install.key
DEFAULT_MIRROR="https://repo-default.voidlinux.org"

export DIALOGRC=/tmp/void-install.dialogrc
echo 'screen_color = (CYAN,BLACK,ON)' > "$DIALOGRC"

# --------------------------------------------------------------------------- #
#  Helpers                                                                    #
# --------------------------------------------------------------------------- #
log()      { printf '[%s] %s\n' "$(date +%T)" "$*" >> "$LOG"; }
run()      { log "+ $*"; "$@" >> "$LOG" 2>&1; }
progress() { log "== $1"; dialog --infobox "$1" 5 70; }

cleanup_keyfile() { [ -f "$KEYFILE" ] && { shred -u "$KEYFILE" 2>/dev/null || rm -f "$KEYFILE"; }; }
trap cleanup_keyfile EXIT

abort() {
  clear
  echo "Installation aborted. Log file: $LOG"
  exit 1
}

die() {
  log "FATAL: $1"
  dialog --title "Error" --msgbox "$1\n\nLast lines of $LOG:\n\n$(tail -n 12 "$LOG" | sed 's/\\/\\\\/g')" 0 0
  abort
}

# ask <dialog args...>  -> answer in $ANSWER, aborts on Cancel/ESC
ask() {
  ANSWER=$(dialog --clear "$@" 3>&1 1>&2 2>&3) || abort
}

# confirm <dialog args...> -> exit status of a --yesno dialog
confirm() {
  dialog --clear "$@" 3>&1 1>&2 2>&3
}

# run a command string inside the target system
in_target() {
  log "chroot: $*"
  chroot "$TARGET" /usr/bin/env -i HOME=/root TERM="${TERM:-linux}" LANG=C.UTF-8 \
    PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin /bin/bash -c "$*" >> "$LOG" 2>&1
}

# partition N of $DISK (handles nvme0n1p1 / mmcblk0p1 naming)
part() {
  if [[ "$DISK" =~ [0-9]$ ]]; then echo "${DISK}p$1"; else echo "${DISK}$1"; fi
}

has() { case " $FEATURES " in *" $1 "*) return 0 ;; esac; return 1; }
add_pkgs() { PACKAGES="$PACKAGES $*"; }
add_svc()  { SERVICES="$SERVICES $*"; }

close_disk() {
  vgchange -an "$VG" >> "$LOG" 2>&1
  [ -b "/dev/mapper/$CRYPT_NAME" ] && cryptsetup close "$CRYPT_NAME" >> "$LOG" 2>&1
  return 0
}

network_ok() { xbps-install -S >> "$LOG" 2>&1; }

# --------------------------------------------------------------------------- #
#  Preparation                                                                #
# --------------------------------------------------------------------------- #
prepare() {
  if [ "$EUID" -ne 0 ]; then
    echo "Please run this installer as root (e.g. 'sudo -i' first)."
    exit 1
  fi
  if ! command -v xbps-install >/dev/null; then
    echo "xbps-install not found: please boot a Void Linux live ISO."
    exit 1
  fi
  if ! command -v dialog >/dev/null; then
    echo "Installing 'dialog' on the live system..."
    xbps-install -Syu xbps && xbps-install -Sy dialog || {
      echo "Could not install dialog. Connect to the network and run this script again."
      exit 1
    }
  fi

  : > "$LOG"
  log "void-install started"
  dmesg -n 1 2>/dev/null

  # clean previous install attempts
  umount -R "$TARGET" >/dev/null 2>&1
  close_disk
}

ensure_tools() {
  local missing="" pair
  for pair in sfdisk:util-linux wipefs:util-linux blkid:util-linux mkfs.ext4:e2fsprogs \
              mkfs.vfat:dosfstools cryptsetup:cryptsetup lvm:lvm2 shred:coreutils; do
    command -v "${pair%%:*}" >/dev/null || missing="$missing ${pair#*:}"
  done
  [ -z "$missing" ] && return 0
  progress "Installing missing tools on the live system:$missing"
  run xbps-install -Syu xbps
  # shellcheck disable=SC2086
  run xbps-install -Sy $missing || die "Could not install:$missing"
}

# --------------------------------------------------------------------------- #
#  Questions                                                                  #
# --------------------------------------------------------------------------- #
ask_keymap() {
  while :; do
    ask --title "Keyboard" --menu "Select your keyboard layout:" 0 0 0 \
      us "English (US)" \
      fr "French" \
      de "German" \
      uk "English (UK)" \
      es "Spanish" \
      it "Italian" \
      be-latin1 "Belgian" \
      custom "Enter a console keymap manually"
    KEYMAP=$ANSWER
    if [ "$KEYMAP" = custom ]; then
      ask --title "Keyboard" --inputbox "Console keymap (see /usr/share/kbd/keymaps):" 0 0 ""
      KEYMAP=$ANSWER
    fi
    [ -n "$KEYMAP" ] && loadkeys "$KEYMAP" >> "$LOG" 2>&1 && break
    dialog --msgbox "Unknown keymap '$KEYMAP'." 0 0
  done

  case "$KEYMAP" in
    uk*) XKB_LAYOUT=gb ;;
    *)   XKB_LAYOUT=${KEYMAP%%[-_]*} ;;
  esac
}

setup_wifi() {
  local ifaces=() i conf ssid psk iface
  for i in /sys/class/net/*; do
    [ -d "$i/wireless" ] && ifaces+=("$(basename "$i")" "wireless")
  done
  if [ ${#ifaces[@]} -eq 0 ]; then
    dialog --msgbox "No wireless interface found." 0 0
    return
  fi

  if command -v nmtui >/dev/null && sv status NetworkManager 2>/dev/null | grep -q '^run'; then
    nmtui
    return
  fi

  ask --title "WiFi" --menu "Wireless interface:" 0 0 0 "${ifaces[@]}"
  iface=$ANSWER
  ask --title "WiFi" --inputbox "Network name (SSID):" 0 0 ""
  ssid=$ANSWER
  ask --title "WiFi" --insecure --passwordbox "Passphrase (empty for an open network):" 0 0
  psk=$ANSWER

  conf=/tmp/wpa-$iface.conf
  if [ -n "$psk" ]; then
    wpa_passphrase "$ssid" "$psk" > "$conf" 2>> "$LOG"
  else
    printf 'network={\n  ssid="%s"\n  key_mgmt=NONE\n}\n' "$ssid" > "$conf"
  fi
  chmod 600 "$conf"

  progress "Connecting to '$ssid'..."
  pkill -f "wpa_supplicant.*-i *$iface" 2>/dev/null
  run ip link set "$iface" up
  run wpa_supplicant -B -i "$iface" -c "$conf"
  sleep 5
  run dhcpcd -n "$iface" || run dhcpcd "$iface"
  sleep 5
}

ask_network() {
  progress "Checking network connection..."
  while ! network_ok; do
    ask --title "Network" --menu "No network connection (or the repository is unreachable)." 0 0 0 \
      wifi  "Connect to WiFi" \
      retry "Retry (e.g. after plugging in a cable)" \
      shell "Open a shell (type 'exit' to come back)"
    case "$ANSWER" in
      wifi)  setup_wifi ;;
      shell) clear; bash ;;
    esac
    progress "Checking network connection..."
  done
}

ask_libc() {
  ask --title "C library" --radiolist "Which Void Linux flavour?" 0 0 0 \
    glibc "glibc (recommended, widest compatibility)" on \
    musl  "musl (smaller, some packages unavailable)" off
  LIBC=$ANSWER
  if [ "$LIBC" = musl ]; then ARCH=x86_64-musl; else ARCH=x86_64; fi
}

ask_mirror() {
  ask --title "Mirror" --radiolist "Select a package mirror:" 0 0 0 \
    "$DEFAULT_MIRROR"                   "Default (CDN)" on \
    "https://repo-fastly.voidlinux.org" "Fastly CDN" off \
    "https://repo-de.voidlinux.org"     "Germany" off \
    "https://repo-fi.voidlinux.org"     "Finland" off \
    custom                              "Enter a URL" off
  MIRROR=$ANSWER
  if [ "$MIRROR" = custom ]; then
    ask --title "Mirror" --inputbox "Mirror base URL (without /current):" 0 0 "$DEFAULT_MIRROR"
    MIRROR=$ANSWER
  fi
  MIRROR=${MIRROR%/}
  if [ "$LIBC" = musl ]; then REPO="$MIRROR/current/musl"; else REPO="$MIRROR/current"; fi
}

ask_disk() {
  local items=() name size model first=on
  while read -r name size model; do
    case "$name" in /dev/zram*|/dev/loop*|/dev/sr*) continue ;; esac
    items+=("$name" "$size ${model:-disk}" "$first")
    first=off
  done < <(lsblk -dpno NAME,SIZE,MODEL -e 7,11)
  [ ${#items[@]} -eq 0 ] && die "No disk found."

  ask --title "Disk" --radiolist "Select the target disk (it will be erased unless you reuse an existing installation):" 0 0 0 "${items[@]}"
  DISK=$ANSWER
  DISK_GB=$(( $(lsblk -bdno SIZE "$DISK") / 1024 / 1024 / 1024 ))
  if [ "$DISK_GB" -lt 20 ]; then
    confirm --title "Disk" --yesno "$DISK is only ${DISK_GB}G. At least 20G is recommended (40G+ with a desktop). Continue anyway?" 0 0 || abort
  fi
}

ask_firmware() {
  if [ -d /sys/firmware/efi ]; then
    if confirm --title "Boot" --yesno "UEFI firmware detected.\n\nInstall a UEFI bootloader? (No = legacy BIOS)" 0 0; then UEFI=y; else UEFI=n; fi
  else
    if confirm --title "Boot" --defaultno --yesno "The live system was booted in legacy BIOS mode.\n\nInstall a UEFI bootloader anyway? (No = legacy BIOS, recommended)" 0 0; then UEFI=y; else UEFI=n; fi
  fi
}

ask_encryption() {
  if confirm --title "Encryption" --yesno "Encrypt the disk (LUKS2 full disk encryption)?\n\nYou will have to type the password at every boot." 0 0; then
    ENCRYPT=y
  else
    ENCRYPT=n
    return
  fi

  local pw1="" pw2="."
  while [ "$pw1" != "$pw2" ] || [ -z "$pw1" ]; do
    ask --title "Disk Encryption" --insecure --passwordbox "Enter the disk encryption password:" 0 0
    pw1=$ANSWER
    ask --title "Disk Encryption" --insecure --passwordbox "Repeat the disk encryption password:" 0 0
    pw2=$ANSWER
    if [ -z "$pw1" ]; then dialog --msgbox "The password can not be empty." 0 0
    elif [ "$pw1" != "$pw2" ]; then dialog --msgbox "The passwords do not match." 0 0; fi
  done
  (umask 077; printf '%s' "$pw1" > "$KEYFILE")
}

# look for a previous installation made by this script, offer to keep /home
detect_previous() {
  WIPE=y
  local p3 pv
  p3=$(part 3)
  [ -b "$p3" ] || return 0

  if [ "$ENCRYPT" = y ]; then
    cryptsetup isLuks "$p3" 2>/dev/null || return 0
    progress "Trying to unlock an existing installation..."
    run cryptsetup open "$p3" "$CRYPT_NAME" -d "$KEYFILE" || { close_disk; return 0; }
    pv=/dev/mapper/$CRYPT_NAME
  else
    pv=$p3
  fi

  run vgscan --mknodes
  run vgchange -ay "$VG"
  sleep 1
  if pvs --noheadings -o vg_name "$pv" 2>/dev/null | grep -qw "$VG" \
     && [ -b "/dev/mapper/$VG-root" ] && [ -b "/dev/mapper/$VG-home" ]; then
    if confirm --title "Reuse" --yesno "An existing installation was found on $DISK.\n\nReinstall the system but KEEP /home?\n\n(No = erase the whole disk)" 0 0; then
      WIPE=n
    fi
  fi
  close_disk

  # the first partition must match the selected boot mode
  if [ "$WIPE" = n ]; then
    local ptype want
    ptype=$(lsblk -no PARTTYPE "$(part 1)" 2>/dev/null | tr '[:upper:]' '[:lower:]')
    if [ "$UEFI" = y ]; then want=c12a7328-f81f-11d2-ba4b-00a0c93ec93b; else want=21686148-6449-6e6f-744e-656564454649; fi
    if [ "$ptype" != "$want" ]; then
      confirm --title "Reuse" --yesno "The existing installation was made for a different boot mode (UEFI/BIOS) and can not be reused.\n\nErase the whole disk instead?" 0 0 || abort
      WIPE=y
    fi
  fi
}

ask_root_size() {
  [ "$WIPE" = y ] || return 0
  local def num unit root_mib vg_mib
  local min_root_mib=5120 min_home_mib=1024   # at least 5G for /, 1G for /home
  # space LVM will get: the disk minus the EFI/BIOS and /boot partitions,
  # the LUKS header and alignment (about 1.6G in total)
  vg_mib=$(( $(lsblk -bdno SIZE "$DISK") / 1024 / 1024 - 1600 ))
  if [ "$DISK_GB" -lt 60 ]; then def="50%"; else def="50G"; fi
  while :; do
    ask --title "Root size" --inputbox "Size of the system volume (/). The rest goes to /home.\n\nAbout $(( vg_mib / 1024 ))G is available.\n\nExamples: 60G, 120G, 50%" 0 0 "$def"
    ROOT_SIZE=$ANSWER
    if ! [[ "$ROOT_SIZE" =~ ^([0-9]+)([MGT]|%)$ ]]; then
      dialog --msgbox "Invalid size '$ROOT_SIZE'." 0 0
      continue
    fi
    num=$(( 10#${BASH_REMATCH[1]} )); unit=${BASH_REMATCH[2]}
    case $unit in
      %) root_mib=$(( vg_mib * num / 100 )) ;;
      M) root_mib=$num ;;
      G) root_mib=$(( num * 1024 )) ;;
      T) root_mib=$(( num * 1024 * 1024 )) ;;
    esac
    if [ "$root_mib" -lt "$min_root_mib" ]; then
      dialog --msgbox "'$ROOT_SIZE' is too small: / needs at least $(( min_root_mib / 1024 ))G." 0 0
    elif [ $(( vg_mib - root_mib )) -lt "$min_home_mib" ]; then
      dialog --msgbox "'$ROOT_SIZE' is too large: it must leave at least $(( min_home_mib / 1024 ))G for /home (about $(( vg_mib / 1024 ))G is available)." 0 0
    else
      break
    fi
  done
}

ask_desktop() {
  ask --title "Desktop" --radiolist "Select your desktop:" 0 0 0 \
    xfce    "XFCE (lightdm)" on \
    i3      "i3 window manager (lightdm)" off \
    kde     "KDE Plasma (sddm)" off \
    gnome   "GNOME (gdm)" off \
    sway    "Sway, Wayland tiling (start with 'sway' from the console)" off \
    minimal "Console only" off
  DESKTOP=$ANSWER
  if [ "$DESKTOP" = minimal ]; then HAS_GUI=n; else HAS_GUI=y; fi
}

ask_features() {
  local gui=off
  [ "$HAS_GUI" = y ] && gui=on
  ask --title "Software" --separate-output --checklist "Select what to install:" 0 0 0 \
    C        "C/C++: gcc, clang, gdb, lldb, valgrind, cmake, meson..." on \
    PYTHON   "Python: pip, venv, pipx, uv, ruff, ipython, pytest" on \
    JSTS     "JS/TS: nodejs, npm, typescript, ts-node, pnpm" on \
    NEOVIM   "Neovim + LSPs (clangd, pyright, ts_ls), tree-sitter, nnn" on \
    RE       "Reverse engineering: radare2, rizin, binwalk, ltrace, yara..." on \
    NET      "Network: nmap, tcpdump, tshark, termshark, socat, mtr..." on \
    GUIDEV   "GUI dev tools: meld, Ghidra, Cutter" "$gui" \
    VIRT     "Virtualization: QEMU/KVM, OVMF (UEFI guests), swtpm" on \
    SSHD     "Enable the SSH server" off
  FEATURES=$(echo "$ANSWER" | tr '\n' ' ')
}

ask_identity() {
  while :; do
    ask --title "Hostname" --inputbox "Hostname:" 0 0 "void"
    HOSTNAME_NEW=$ANSWER
    [[ "$HOSTNAME_NEW" =~ ^[a-zA-Z0-9][a-zA-Z0-9-]{0,62}$ ]] && break
    dialog --msgbox "Invalid hostname." 0 0
  done

  local tz=UTC
  if [ -L /etc/localtime ]; then
    tz=$(readlink /etc/localtime | sed 's|.*/zoneinfo/||')
  fi
  while :; do
    ask --title "Timezone" --inputbox "Timezone (e.g. Europe/Paris, America/New_York, UTC):" 0 0 "$tz"
    TIMEZONE=$ANSWER
    [ -n "$TIMEZONE" ] && { [ ! -d /usr/share/zoneinfo ] || [ -f "/usr/share/zoneinfo/$TIMEZONE" ]; } && break
    dialog --msgbox "Unknown timezone '$TIMEZONE'." 0 0
  done

  while :; do
    ask --title "User" --inputbox "Username:" 0 0 ""
    USERNAME=$ANSWER
    [[ "$USERNAME" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] && [ "$USERNAME" != root ] && break
    dialog --msgbox "Invalid username (lowercase letters, digits, '-' and '_')." 0 0
  done

  local pw1="" pw2="."
  while [ "$pw1" != "$pw2" ] || [ -z "$pw1" ]; do
    ask --title "User Password" --insecure --passwordbox "Password for $USERNAME (also used for root):" 0 0
    pw1=$ANSWER
    ask --title "User Password" --insecure --passwordbox "Repeat the password:" 0 0
    pw2=$ANSWER
    if [ -z "$pw1" ]; then dialog --msgbox "The password can not be empty." 0 0
    elif [ "$pw1" != "$pw2" ]; then dialog --msgbox "The passwords do not match." 0 0; fi
  done
  USERPW=$pw1
}

# --------------------------------------------------------------------------- #
#  Package / service selection                                                #
# --------------------------------------------------------------------------- #
build_selection() {
  PACKAGES="$PKG_BASE"
  SERVICES="dbus NetworkManager chronyd"

  if [ "$UEFI" = y ]; then add_pkgs "$PKG_UEFI"; else add_pkgs "$PKG_BIOS"; fi

  case "$DESKTOP" in
    xfce)  add_pkgs "$PKG_GUI_COMMON $PKG_X11 $PKG_XFCE";  add_svc elogind lightdm ;;
    i3)    add_pkgs "$PKG_GUI_COMMON $PKG_X11 $PKG_I3";    add_svc elogind lightdm ;;
    kde)   add_pkgs "$PKG_GUI_COMMON $PKG_X11 $PKG_KDE";   add_svc elogind sddm ;;
    gnome) add_pkgs "$PKG_GUI_COMMON $PKG_X11 $PKG_GNOME"; add_svc elogind gdm ;;
    sway)  add_pkgs "$PKG_GUI_COMMON $PKG_SWAY";           add_svc elogind ;;
  esac

  has C        && add_pkgs "$PKG_DEV_C"
  has PYTHON   && add_pkgs "$PKG_DEV_PY"
  has JSTS     && add_pkgs "$PKG_DEV_JS"
  has NEOVIM   && add_pkgs "$PKG_NEOVIM"
  has RE       && add_pkgs "$PKG_RE"
  has NET      && add_pkgs "$PKG_NET"
  has GUIDEV   && [ "$HAS_GUI" = y ] && add_pkgs "$PKG_GUI_DEV"
  has SSHD     && add_svc sshd
  has VIRT     && add_pkgs "$PKG_VIRT"

  # remove duplicates, keep order
  # shellcheck disable=SC2086
  PACKAGES=$(printf '%s\n' $PACKAGES | awk 'NF && !seen[$0]++' | tr '\n' ' ')
}

show_summary() {
  local s p1 p2 p3
  p1=$(part 1); p2=$(part 2); p3=$(part 3)
  if [ "$WIPE" = y ]; then
    s="\Z1\ZbWARNING: ALL DATA ON $DISK WILL BE DELETED!\Zn\n\n"
    if [ "$UEFI" = y ]; then s+=" - $p1  EFI system (512M)\n"; else s+=" - $p1  BIOS boot (1M)\n"; fi
    s+=" - $p2  /boot (1G)\n"
    if [ "$ENCRYPT" = y ]; then s+=" - $p3  LUKS2 encrypted LVM\n"; else s+=" - $p3  LVM\n"; fi
    s+="     - $VG-root  /      ($ROOT_SIZE)\n     - $VG-home  /home  (rest)\n"
  else
    s="\Z1\ZbWARNING: the system on $DISK will be reinstalled.\Zn\n\n"
    s+=" - $p1, $p2 and $VG-root are formatted\n - $VG-home (/home) is KEPT\n"
  fi
  s+="\nBoot mode:  \Zb$([ "$UEFI" = y ] && echo UEFI || echo BIOS)\Zn"
  s+="\nEncrypted:  \Zb$ENCRYPT\Zn"
  s+="\nVoid:       \Zb$LIBC\Zn  ($REPO)"
  s+="\nDesktop:    \Zb$DESKTOP\Zn"
  s+="\nSoftware:   \Zb${FEATURES:-none}\Zn"
  s+="\nKeymap:     \Zb$KEYMAP\Zn"
  s+="\nTimezone:   \Zb$TIMEZONE\Zn"
  s+="\nHostname:   \Zb$HOSTNAME_NEW\Zn"
  s+="\nUser:       \Zb$USERNAME\Zn (sudo, same password for root)"
  s+="\nPackages:   \Zb$(wc -w <<< "$PACKAGES")\Zn"
  s+="\n\nDo you want to continue?"

  confirm --title "Summary" --colors --yesno "$s" 0 0 || abort
}

# --------------------------------------------------------------------------- #
#  Disk setup                                                                 #
# --------------------------------------------------------------------------- #
setup_disk() {
  local p1 p2 p3 pv p1spec
  p1=$(part 1); p2=$(part 2); p3=$(part 3)

  if [ "$WIPE" = y ]; then
    progress "Partitioning $DISK..."
    run wipefs -af "$DISK"
    if [ "$UEFI" = y ]; then
      p1spec="size=512MiB, type=U, name=EFI"
    else
      p1spec="size=1MiB, type=21686148-6449-6E6F-744E-656564454649, name=BIOS"
    fi
    run sfdisk --wipe always --wipe-partitions always "$DISK" <<EOF || die "Partitioning $DISK failed."
label: gpt
$p1spec
size=1GiB, type=L, name=boot
type=L, name=system
EOF
    udevadm settle 2>/dev/null; sleep 2
  fi

  if [ "$ENCRYPT" = y ]; then
    if [ "$WIPE" = y ]; then
      progress "Encrypting $p3 (LUKS2)..."
      run cryptsetup luksFormat --type luks2 --batch-mode "$p3" -d "$KEYFILE" || die "luksFormat failed."
    fi
    run cryptsetup open "$p3" "$CRYPT_NAME" -d "$KEYFILE" || die "Could not unlock $p3."
    pv=/dev/mapper/$CRYPT_NAME
  else
    pv=$p3
  fi

  if [ "$WIPE" = y ]; then
    progress "Creating LVM volumes..."
    run pvcreate -ffy "$pv" || die "pvcreate failed."
    run vgcreate "$VG" "$pv" || die "vgcreate failed."
    if [[ "$ROOT_SIZE" == *% ]]; then
      run lvcreate -y -n root -l "${ROOT_SIZE}VG" "$VG" || die "lvcreate root failed."
    else
      run lvcreate -y -n root -L "$ROOT_SIZE" "$VG" || die "lvcreate root failed (is $ROOT_SIZE larger than the disk?)."
    fi
    run lvcreate -y -n home -l 100%FREE "$VG" || die "lvcreate home failed."
    progress "Formatting /home..."
    run mkfs.ext4 -F -L home "/dev/mapper/$VG-home" || die "mkfs /home failed."
  else
    run vgscan --mknodes
    run vgchange -ay "$VG" || die "Could not activate the volume group."
  fi

  progress "Formatting partitions..."
  if [ "$UEFI" = y ]; then
    run mkfs.vfat -F 32 -n EFI "$p1" || die "mkfs EFI failed."
  fi
  run mkfs.ext4 -F -L boot "$p2" || die "mkfs /boot failed."
  run mkfs.ext4 -F -L root "/dev/mapper/$VG-root" || die "mkfs / failed."

  progress "Mounting filesystems..."
  run mount "/dev/mapper/$VG-root" "$TARGET" || die "Mounting / failed."
  mkdir -p "$TARGET/boot" "$TARGET/home"
  run mount "$p2" "$TARGET/boot" || die "Mounting /boot failed."
  run mount "/dev/mapper/$VG-home" "$TARGET/home" || die "Mounting /home failed."
  if [ "$UEFI" = y ]; then
    mkdir -p "$TARGET/boot/efi"
    run mount "$p1" "$TARGET/boot/efi" || die "Mounting /boot/efi failed."
  fi

  UUID_ROOT=$(blkid -o value -s UUID "/dev/mapper/$VG-root")
  UUID_HOME=$(blkid -o value -s UUID "/dev/mapper/$VG-home")
  UUID_BOOT=$(blkid -o value -s UUID "$p2")
  [ "$UEFI" = y ] && UUID_EFI=$(blkid -o value -s UUID "$p1")
  [ "$ENCRYPT" = y ] && UUID_CRYPT=$(blkid -o value -s UUID "$p3")
}

# --------------------------------------------------------------------------- #
#  Base system                                                                #
# --------------------------------------------------------------------------- #
bootstrap() {
  local try f
  mkdir -p "$TARGET/var/db/xbps/keys"
  cp -a /var/db/xbps/keys/. "$TARGET/var/db/xbps/keys/"

  for try in 1 2 3; do
    progress "Installing the base system ($LIBC), attempt $try/3...\n(details: tail -f $LOG on tty2)"
    XBPS_ARCH=$ARCH run xbps-install -Sy -r "$TARGET" -R "$REPO" base-system && break
    [ "$try" = 3 ] && die "Installing base-system failed."
    sleep 3
  done

  # use the chosen mirror inside the new system
  mkdir -p "$TARGET/etc/xbps.d"
  echo "repository=$REPO" > "$TARGET/etc/xbps.d/00-repository-main.conf"

  # chroot environment
  for f in sys dev proc; do
    mkdir -p "$TARGET/$f"
    mount --rbind "/$f" "$TARGET/$f" && mount --make-rslave "$TARGET/$f"
  done
  cp -L /etc/resolv.conf "$TARGET/etc/resolv.conf"

  progress "Enabling the nonfree repository..."
  in_target "xbps-install -Sy void-repo-nonfree" || log "WARNING: void-repo-nonfree failed"
  for f in "$TARGET"/usr/share/xbps.d/*-repository-*.conf; do
    [ -f "$f" ] || continue
    sed "s|https://repo-default.voidlinux.org|$MIRROR|g" "$f" > "$TARGET/etc/xbps.d/$(basename "$f")"
  done
  in_target "xbps-install -S" || die "Could not sync the repositories."
}

configure_base() {
  progress "Configuring the base system..."
  local T=$TARGET

  echo "$HOSTNAME_NEW" > "$T/etc/hostname"
  grep -q "$HOSTNAME_NEW" "$T/etc/hosts" 2>/dev/null || echo "127.0.1.1 $HOSTNAME_NEW" >> "$T/etc/hosts"

  sed -i '/^#\?KEYMAP=/d; /^#\?HARDWARECLOCK=/d' "$T/etc/rc.conf"
  printf 'KEYMAP="%s"\nHARDWARECLOCK="UTC"\n' "$KEYMAP" >> "$T/etc/rc.conf"

  if [ ! -f "$T/usr/share/zoneinfo/$TIMEZONE" ]; then
    log "WARNING: timezone $TIMEZONE not found, using UTC"
    TIMEZONE=UTC
  fi
  ln -sf "/usr/share/zoneinfo/$TIMEZONE" "$T/etc/localtime"

  if [ "$LIBC" = glibc ]; then
    sed -i 's/^#\s*\(en_US.UTF-8 UTF-8\)/\1/' "$T/etc/default/libc-locales"
    echo "LANG=en_US.UTF-8" > "$T/etc/locale.conf"
    in_target "xbps-reconfigure -f glibc-locales"
  fi

  {
    echo "# <file system>  <dir>  <type>  <options>  <dump>  <pass>"
    echo "UUID=$UUID_ROOT  /          ext4   defaults,noatime  0 1"
    echo "UUID=$UUID_BOOT  /boot      ext4   defaults,noatime  0 2"
    [ "$UEFI" = y ] && echo "UUID=$UUID_EFI  /boot/efi  vfat   defaults,umask=0077  0 2"
    echo "UUID=$UUID_HOME  /home      ext4   defaults,noatime  0 2"
    echo "tmpfs  /tmp  tmpfs  defaults,nosuid,nodev  0 0"
  } > "$T/etc/fstab"

  mkdir -p "$T/etc/dracut.conf.d"
  {
    echo 'hostonly="yes"'
    if [ "$ENCRYPT" = y ]; then echo 'add_dracutmodules+=" crypt lvm "'; else echo 'add_dracutmodules+=" lvm "'; fi
  } > "$T/etc/dracut.conf.d/10-void-install.conf"
}

# --------------------------------------------------------------------------- #
#  Packages                                                                   #
# --------------------------------------------------------------------------- #
install_packages() {
  local pkg i=0 total try ok
  PACKAGES_VALID=""
  PACKAGES_INVALID=""
  PACKAGES_FAILED=""

  total=$(wc -w <<< "$PACKAGES")
  for pkg in $PACKAGES; do
    i=$((i + 1))
    echo $((i * 100 / total)) | dialog --gauge "Checking package ($i/$total): $pkg" 7 70 0
    if chroot "$TARGET" xbps-query -R "$pkg" >/dev/null 2>&1; then
      PACKAGES_VALID="$PACKAGES_VALID $pkg"
    else
      PACKAGES_INVALID="$PACKAGES_INVALID $pkg"
    fi
  done
  log "unavailable packages:$PACKAGES_INVALID"

  if [ -n "$PACKAGES_INVALID" ]; then
    confirm --title "Warning" --yes-label "Continue" --no-label "Abort" --yesno \
      "These packages are not available in the $LIBC repository and will be skipped:\n\n$PACKAGES_INVALID" 0 0 || abort
  fi

  i=0
  total=$(wc -w <<< "$PACKAGES_VALID")
  for pkg in $PACKAGES_VALID; do
    i=$((i + 1))
    echo $((i * 100 / total)) | dialog --gauge "Installing packages ($i/$total): $pkg" 7 70 0
    chroot "$TARGET" xbps-query "$pkg" >/dev/null 2>&1 && continue
    ok=n
    for try in 1 2 3; do
      if in_target "xbps-install -y $pkg"; then ok=y; break; fi
      sleep 2
    done
    [ "$ok" = y ] || PACKAGES_FAILED="$PACKAGES_FAILED $pkg"
  done
  log "failed packages:$PACKAGES_FAILED"
}

# --------------------------------------------------------------------------- #
#  Users                                                                      #
# --------------------------------------------------------------------------- #
create_user() {
  progress "Creating user $USERNAME..."
  local g
  in_target "id -u $USERNAME" || in_target "useradd -m -s /bin/bash $USERNAME" || die "useradd failed."
  for g in $UGROUPS; do
    in_target "getent group $g >/dev/null && usermod -aG $g $USERNAME"
  done
  printf '%s:%s\n' "$USERNAME" "$USERPW" | chroot "$TARGET" chpasswd || die "Setting the user password failed."
  printf 'root:%s\n' "$USERPW" | chroot "$TARGET" chpasswd
  in_target "chsh -s /bin/bash root"

  mkdir -p "$TARGET/etc/sudoers.d"
  echo '%wheel ALL=(ALL:ALL) ALL' > "$TARGET/etc/sudoers.d/wheel"
  chmod 440 "$TARGET/etc/sudoers.d/wheel"

  # a reused /home may belong to an old uid
  in_target "chown -R $USERNAME:$USERNAME /home/$USERNAME"
}

# --------------------------------------------------------------------------- #
#  Desktop                                                                    #
# --------------------------------------------------------------------------- #
configure_desktop() {
  [ "$HAS_GUI" = y ] || return 0
  progress "Configuring the desktop..."
  local T=$TARGET H=$TARGET/home/$USERNAME

  # PipeWire as the sound server (PulseAudio and ALSA compatibility)
  mkdir -p "$T/etc/pipewire/pipewire.conf.d" "$T/etc/xdg/autostart" "$T/etc/alsa/conf.d"
  ln -sf /usr/share/examples/wireplumber/10-wireplumber.conf "$T/etc/pipewire/pipewire.conf.d/"
  ln -sf /usr/share/examples/pipewire/20-pipewire-pulse.conf "$T/etc/pipewire/pipewire.conf.d/"
  ln -sf /usr/share/applications/pipewire.desktop "$T/etc/xdg/autostart/"
  ln -sf /usr/share/alsa/alsa.conf.d/50-pipewire.conf "$T/etc/alsa/conf.d/"
  ln -sf /usr/share/alsa/alsa.conf.d/99-pipewire-default.conf "$T/etc/alsa/conf.d/"

  # X11 keyboard layout
  if [ "$DESKTOP" != sway ]; then
    mkdir -p "$T/etc/X11/xorg.conf.d"
    cat > "$T/etc/X11/xorg.conf.d/00-keyboard.conf" <<EOF
Section "InputClass"
    Identifier "system-keyboard"
    MatchIsKeyboard "on"
    Option "XkbLayout" "$XKB_LAYOUT"
EndSection
EOF
  fi

  # tilix wants the VTE shell integration
  mkdir -p "$T/etc/bash/bashrc.d"
  cat > "$T/etc/bash/bashrc.d/tilix-vte.sh" <<'EOF'
# VTE integration for tilix (keeps the working directory in new tabs/splits)
if [ -n "$TILIX_ID" ] || [ -n "$VTE_VERSION" ]; then
  for _vte in /etc/profile.d/vte*.sh; do [ -r "$_vte" ] && . "$_vte"; done
  unset _vte
fi
EOF

  case "$DESKTOP" in
    xfce)
      # tilix as the XFCE default terminal
      mkdir -p "$T/usr/local/share/xfce4/helpers" "$T/etc/xdg/xfce4"
      cat > "$T/usr/local/share/xfce4/helpers/tilix.desktop" <<'EOF'
[Desktop Entry]
NoDisplay=true
Version=1.0
Encoding=UTF-8
Type=X-XFCE-Helper
X-XFCE-Category=TerminalEmulator
X-XFCE-Commands=tilix
X-XFCE-CommandsWithParameter=tilix -e "%s"
Icon=com.gexperts.Tilix
Name=Tilix
EOF
      if [ -f "$T/etc/xdg/xfce4/helpers.rc" ] && grep -q '^TerminalEmulator=' "$T/etc/xdg/xfce4/helpers.rc"; then
        sed -i 's/^TerminalEmulator=.*/TerminalEmulator=tilix/' "$T/etc/xdg/xfce4/helpers.rc"
      else
        echo "TerminalEmulator=tilix" >> "$T/etc/xdg/xfce4/helpers.rc"
      fi
      ;;
    i3)
      if [ -f "$T/etc/i3/config" ] && [ ! -e "$H/.config/i3/config" ]; then
        mkdir -p "$H/.config/i3"
        sed -e 's/i3-sensible-terminal/tilix/' \
            -e 's|^bindsym \$mod+d exec.*dmenu_run.*|bindsym $mod+d exec --no-startup-id rofi -show drun|' \
            "$T/etc/i3/config" > "$H/.config/i3/config"
        local extra="exec --no-startup-id picom -b"$'\n'"exec --no-startup-id dunst"
        grep -q 'dex --autostart' "$H/.config/i3/config" || extra+=$'\n'"exec --no-startup-id dex --autostart --environment i3"
        grep -q 'xss-lock' "$H/.config/i3/config" || extra+=$'\n'"exec --no-startup-id xss-lock --transfer-sleep-lock -- i3lock --nofork"
        grep -q 'nm-applet' "$H/.config/i3/config" || extra+=$'\n'"exec --no-startup-id nm-applet"
        printf '\n# --- added by void-install\n%s\n' "$extra" >> "$H/.config/i3/config"
      fi
      ;;
    sway)
      if [ -f "$T/etc/sway/config" ] && [ ! -e "$H/.config/sway/config" ]; then
        mkdir -p "$H/.config/sway"
        sed 's/^set \$term .*/set $term tilix/' "$T/etc/sway/config" > "$H/.config/sway/config"
        cat >> "$H/.config/sway/config" <<EOF

# --- added by void-install
input type:keyboard {
    xkb_layout $XKB_LAYOUT
}
exec dex --autostart --environment sway
EOF
      fi
      ;;
  esac

  in_target "chown -R $USERNAME:$USERNAME /home/$USERNAME"
}

# --------------------------------------------------------------------------- #
#  Dev tooling (npm globals, Neovim checks)                                   #
# --------------------------------------------------------------------------- #
post_install() {
  progress "Installing developer tools (npm, Neovim, ...)..."
  local script=$TARGET/root/void-postinstall.sh
  {
    echo '#!/bin/bash'
    printf 'FEATURES=%q\n' "$FEATURES"
    cat <<'EOF'
has() { case " $FEATURES " in *" $1 "*) return 0 ;; esac; return 1; }
npm_global() { local p; for p in "$@"; do echo "npm: $p"; npm install -g "$p" || echo "WARNING: npm $p failed"; done; }

if command -v npm >/dev/null; then
  has JSTS && npm_global typescript ts-node pnpm
  if has NEOVIM; then
    npm_global pyright typescript typescript-language-server prettier
    command -v tree-sitter >/dev/null || npm_global tree-sitter-cli
  fi
fi

if has NEOVIM; then
  echo "neovim: $(nvim --version 2>/dev/null | head -n1)"
  if python3 -m venv /tmp/venv-check; then echo "python venv: OK"; else echo "WARNING: python3 -m venv is broken"; fi
  rm -rf /tmp/venv-check
fi
exit 0
EOF
  } > "$script"
  chmod 700 "$script"
  in_target "bash /root/void-postinstall.sh"
  rm -f "$script"
}

# --------------------------------------------------------------------------- #
#  Services and bootloader                                                    #
# --------------------------------------------------------------------------- #
enable_services() {
  progress "Enabling services..."
  local s dir=$TARGET/etc/runit/runsvdir/default
  mkdir -p "$dir"
  for s in $SERVICES; do
    if [ -d "$TARGET/etc/sv/$s" ]; then
      ln -sf "/etc/sv/$s" "$dir/$s"
    else
      log "WARNING: service $s not found"
    fi
  done
}

install_bootloader() {
  progress "Installing the bootloader..."
  local cmdline="rd.lvm.vg=$VG" grubcfg=$TARGET/etc/default/grub
  [ "$ENCRYPT" = y ] && cmdline="rd.luks.uuid=$UUID_CRYPT $cmdline"

  if grep -q '^GRUB_CMDLINE_LINUX_DEFAULT=' "$grubcfg"; then
    sed -i "s|^GRUB_CMDLINE_LINUX_DEFAULT=\"\(.*\)\"|GRUB_CMDLINE_LINUX_DEFAULT=\"\1 $cmdline\"|" "$grubcfg"
  else
    echo "GRUB_CMDLINE_LINUX_DEFAULT=\"loglevel=4 $cmdline\"" >> "$grubcfg"
  fi

  if [ "$UEFI" = y ]; then
    in_target "grub-install --target=x86_64-efi --efi-directory=/boot/efi --bootloader-id=void" \
      || die "grub-install (UEFI) failed."
    # fallback path for firmware that forgets NVRAM entries
    in_target "grub-install --target=x86_64-efi --efi-directory=/boot/efi --removable"
  else
    in_target "grub-install --target=i386-pc $DISK" || die "grub-install (BIOS) failed."
  fi

  progress "Generating the initramfs (this takes a while)..."
  in_target "xbps-reconfigure -fa" || log "WARNING: xbps-reconfigure -fa reported errors"
  in_target "grub-mkconfig -o /boot/grub/grub.cfg" || die "grub-mkconfig failed."

  if [ "$ENCRYPT" = y ] && ! in_target "lsinitrd /boot/initramfs-*.img | grep -q cryptsetup"; then
    log "WARNING: cryptsetup not found in the initramfs"
    dialog --title "Warning" --msgbox "cryptsetup was not found in the initramfs: the system may not boot.\nCheck $LOG before rebooting." 0 0
  fi
}

finish() {
  progress "Finishing..."
  sync
  umount -R "$TARGET" >> "$LOG" 2>&1
  close_disk
  cleanup_keyfile
  cp "$LOG" /root/void-install.log 2>/dev/null

  local msg="Installation completed.\n"
  [ -n "$PACKAGES_INVALID" ] && msg+="\nSkipped (not in the repository):\n$PACKAGES_INVALID\n"
  [ -n "$PACKAGES_FAILED" ] && msg+="\nFailed to install:\n$PACKAGES_FAILED\n"
  [ "$DESKTOP" = sway ] && msg+="\nLog in on the console and type 'sway' to start the desktop.\n"
  msg+="\nThe log is in $LOG.\n\nReboot now?"
  if confirm --title "Done" --yesno "$msg" 0 0; then
    reboot
  fi
  clear
}

# --------------------------------------------------------------------------- #
#  Main                                                                       #
# --------------------------------------------------------------------------- #
prepare
ask_keymap
ask_network
ensure_tools
ask_libc
ask_mirror
ask_disk
ask_firmware
ask_encryption
detect_previous
ask_root_size
ask_desktop
ask_features
ask_identity
build_selection
show_summary

setup_disk
bootstrap
configure_base
install_packages
create_user
configure_desktop
post_install
enable_services
install_bootloader
finish
