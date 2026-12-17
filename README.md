# void-install

A simple, `dialog` based installer for [Void Linux](https://voidlinux.org), inspired by [arch-install](https://github.com/shagu/arch-install).

It answers a few questions, then installs a ready-to-use **development workstation**: C/C++, Python and JS/TS toolchains, Neovim, reverse engineering and network tools and the desktop of your choice.

> [!WARNING]
> This script **erases the selected disk**. The only exception is reinstalling over a previous void-install system while keeping `/home`.

## Features

- **Boot:** UEFI or legacy BIOS (GRUB), GPT partition table
- **Encryption:** optional LUKS2 full disk encryption, with LVM volumes for `/` and `/home`
- **Reinstall:** finds a previous install and lets you reinstall the system while keeping `/home`
- **Flavours:** glibc or musl, and a choice of package mirror
- **Desktops:** **XFCE** (default), i3, KDE Plasma, GNOME, Sway or console only
- **Desktop basics:** **tilix** as the terminal, PipeWire for sound, NetworkManager for the network
- **Software groups** you pick from a checklist

## Quick start

1. Download the official **Void Linux live ISO** (`base` or `xfce`, x86_64 glibc) from
   <https://voidlinux.org/download/>.
2. Write it to a USB stick (e.g. `dd if=void-live-*.iso of=/dev/sdX bs=4M status=progress`)
   and boot it.
3. Log in as `root`, password `voidlinux`.
4. Get `void-install.sh` onto the live system: from a second USB stick, or download it:
   ```sh
   xbps-install -Sy curl
   curl -LO <raw URL of void-install.sh in your repository>
   ```
5. Run it:
   ```sh
   bash void-install.sh
   ```

No cable connection? The installer offers to connect to WiFi when it can't reach the repository.

## What gets installed

**Always:** base system, kernel headers, firmware, NetworkManager, chrony, OpenSSH, sudo, git, curl, wget, rsync, vim, tmux, btop, ripgrep, fd, fzf, jq, tree, archivers, man pages, xtools.

| Group                             | Packages                                                                                                                                                                    |
| --------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **C/C++**                         | gcc, clang, clang-tools-extra (clangd, clang-format, clang-tidy), llvm, gdb, lldb, valgrind, cmake, meson, ninja, autotools, bear, cppcheck, universal-ctags, dev man pages |
| **Python**                        | python3, pip, venv, pipx, uv, ruff, ipython, pytest                                                                                                                         |
| **JS/TS**                         | nodejs and npm, `typescript`, `ts-node`, `pnpm`                                                                                                                             |
| **Neovim**                        | neovim, tree-sitter-cli, ripgrep, nnn, universal-ctags, clangd and clang-format, `pyright`, `typescript-language-server`, `prettier`, xclip or wl-clipboard                 |
| **Reverse engineering**           | binutils, radare2, rizin, binwalk, patchelf, elfutils, hexyl, xxd, nasm, upx, yara, strace, ltrace, checksec                                                                |
| **Network**                       | nmap, tcpdump, tshark and termshark, netcat, socat, iperf3, mtr, traceroute, dig, whois, ethtool, iw, aircrack-ng, iftop, nethogs, arp-scan                                 |
| **GUI dev tools** (desktops only) | meld, Ghidra, Cutter                                                                                                                                                        |
| **Virtualization**                | qemu, libvirt, virt-manager (desktops only), virt-install, OVMF (UEFI guests), swtpm, dnsmasq                                                                               |

**Desktops:**

| Desktop        | Login                |
| -------------- | -------------------- |
| XFCE (default) | lightdm              |
| i3             | lightdm              |
| KDE Plasma     | sddm                 |
| GNOME          | gdm                  |
| Sway           | console: type `sway` |
| Console        | getty                |

Your user is added to `wheel` (sudo), `audio`, `video`, `input`, `network`, `kvm`, `wireshark`, `plugdev` and `libvirt` (when virtualization is selected).

## Disk layout

| Partition | Content                                                                                      |
| --------- | -------------------------------------------------------------------------------------------- |
| p1        | EFI system partition 512M, mounted on `/boot/efi` (UEFI), or a 1M BIOS boot partition (BIOS) |
| p2        | `/boot`, ext4, 1G, **not encrypted**                                                         |
| p3        | LUKS2 (optional) → LVM volume group `void` → `void-root` (`/`) and `void-home` (`/home`)     |

All filesystems are ext4. `/tmp` is a tmpfs. There is no swap.

## Customizing

All package lists are plain variables at the top of `void-install.sh` (`PKG_BASE`, `PKG_DEV_C`, `PKG_NEOVIM`, `PKG_XFCE`, …). Add or remove packages there.

Packages that don't exist are skipped, so a typo won't break the install.

Other settings you may want to change in the script:

| Setting                         | Where                                            |
| ------------------------------- | ------------------------------------------------ |
| Default size of `/`             | `ask_root_size` (50G, or 50% on disks under 60G) |
| System language (`en_US.UTF-8`) | `configure_base`                                 |
| User groups                     | `UGROUPS`                                        |
| Enabled services                | `build_selection` (`SERVICES`)                   |
| Keymaps in the menu             | `ask_keymap`                                     |
