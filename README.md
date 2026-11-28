# CHR Install

Bash installer that replaces a running Ubuntu or AlmaLinux system with [MikroTik Cloud Hosted Router (CHR)](https://help.mikrotik.com/docs/spaces/ROS/pages/24805410/Cloud+Hosted+Router+CHR). It downloads the official CHR disk image, writes a first-boot script, copies the image onto the boot disk, and reboots into RouterOS.

[![License: Unlicense](https://img.shields.io/badge/license-Unlicense-blue.svg)](https://unlicense.org)

## Warning

This installer **erases the target disk** and reboots the machine. The current operating system, partitions, and data on that disk are destroyed. Run it only on a host you intend to convert entirely to CHR, such as a VPS, a dedicated server, or a virtual machine.

There is no uninstall step. Take backups before you start, and confirm the target disk before the script writes to it.

## What it does

1. Requires root and detects the OS from `/etc/os-release`.
2. Installs any missing tools with `apt` on Debian-family systems or `dnf`/`yum` on RHEL-family systems.
3. Checks that `/root/chr-install` has at least 1.5 GiB free.
4. Downloads the official image from `download.mikrotik.com` for the host architecture.
5. Extracts a gzip or ZIP archive and locates the `.img` file.
6. Mounts the image partition that contains the `rw` directory.
7. Writes `autorun.scr` so the first boot requests DHCP on `ether1` through `ether5`.
8. Resolves the boot disk, writes the image with `dd`, syncs, and reboots.

If SELinux is Enforcing, the script sets it to Permissive only while the image is mounted, then restores Enforcing before the disk write.

## Requirements

- Root access
- Ubuntu or AlmaLinux. Other Debian-family and RHEL-family systems are accepted when `/etc/os-release` identifies them as Debian, Ubuntu, AlmaLinux, Rocky Linux, CentOS, RHEL, or Fedora
- x86_64 or arm64 (`aarch64`)
- Outbound HTTPS access to `download.mikrotik.com`
- At least 1.5 GiB free under `/root`

The default RouterOS version is **7.25.2**.

## Install

Download the script, read it, then run it as root:

```bash
curl -fsSL https://raw.githubusercontent.com/MrAriaNet/chr-install/main/installer.sh -o installer.sh
less installer.sh
sudo bash installer.sh
```

Choose a RouterOS version or a specific disk:

```bash
sudo VERSION=7.25.2 DISK=/dev/vda bash installer.sh
```

`DISK` may be a full path (`/dev/vda`) or a short name (`vda`). When `DISK` is omitted, the script uses the disk that holds `/`.

## Options

| Variable  | Default    | Purpose                                      |
| --------- | ---------- | -------------------------------------------- |
| `VERSION` | `7.25.2`   | RouterOS CHR release to download             |
| `DISK`    | boot disk  | Block device that will be overwritten        |

Image URLs:

- x86_64: `https://download.mikrotik.com/routeros/<version>/chr-<version>.img.zip`
- arm64: `https://download.mikrotik.com/routeros/<version>/chr-<version>-arm64.img.zip`

## First boot

After reboot, CHR runs `autorun.scr`. The script waits 60 seconds, then tries to add a DHCP client on `ether1`, `ether2`, `ether3`, `ether4`, and `ether5`. Each client requests a default route, peer DNS, and peer NTP. A missing interface is ignored.

Sign in with the normal CHR first-login account and set a password before exposing the router. MikroTik documents the first-login flow in the [CHR manual](https://help.mikrotik.com/docs/spaces/ROS/pages/24805410/Cloud+Hosted+Router+CHR).

## Packages the installer may add

The script installs a package only when the matching command or CA bundle is missing:

| Command            | Package           |
| ------------------ | ----------------- |
| `curl`             | `curl`            |
| `gunzip`           | `gzip`            |
| `unzip`            | `unzip`           |
| `awk`              | `gawk`            |
| `find`             | `findutils`       |
| `sfdisk`, `mount`, `losetup`, `findmnt`, `lsblk` | `util-linux` |
| `dd`, `od`         | `coreutils`       |
| CA bundle          | `ca-certificates` |

An existing `awk`, including `mawk`, is left in place.

## License

This installer is released into the public domain under the [Unlicense](https://unlicense.org). See [LICENSE](LICENSE).

The CHR disk image is downloaded from MikroTik at install time. RouterOS and CHR remain MikroTik software and are not covered by the Unlicense. This project is not affiliated with MikroTik.
