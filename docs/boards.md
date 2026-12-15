# Boards: a kernel per kind of machine

How bunix runs on machines that need a kernel of their own: a Raspberry
Pi 4, a Jetson Orin Nano.  The general design stays: a read-only `/usr`
checked by dm-verity, A/B slots, systemd-sysupdate, unified kernel images
and system extensions (`docs/updates.md`).  How a machine's owner signs
their own kernel, modules or `/usr` is `docs/owner-signing.md`.

Status: design, written 2026-12-15; nothing built.

Terms used here:

* **kernel image**: the unified kernel image on the ESP -- the kernel,
  its initrd and its command line in one signed file.  "Kernel" alone is
  the kernel inside it.
* **board**: a kind of machine bunix builds a kernel for.
* **board extension**: a system extension of one board, built and signed
  with each release, as the desktop extension is.

## The problem

Today a release has one kernel per architecture: its image, modules and
firmware are in `/usr` (`nix/images/system.nix`), and the kernel image
carries `usrhash=`, so it starts that one `/usr` and no other.  Two
machines do not fit:

* A Raspberry Pi 4's Cortex-A72 cannot use 16K pages, which the arm64
  kernel has for Apple Silicon.  It needs a 4K kernel, and Raspberry
  Pi's boot files and U-Boot before systemd-boot.
* A Jetson Orin Nano's display works only with NVIDIA's kernel and its
  out-of-tree modules (nvdisplay, nvgpu) and closed libraries.

Neither belongs in the `/usr` every arm64 machine runs.

Not this design's to fix: a Raspberry Pi 4 has no verified boot, and a
Jetson Orin's Secure Boot means burning fuses with NVIDIA's tools, which
cannot be undone.

## The boards

```
pc      x86-64   today's kernel; no board extension
apple   arm64    today's kernel, 16K pages; no board extension;
                 the arm64 virtual machine too
rpi4    arm64    Aurora's source, 4K pages, BCM2711 built in
orin    arm64    NVIDIA's (JetPack 7.2.1, L4T r39.2.1, Linux 6.8.12),
                 4K pages
```

A machine has one board, chosen when bunix is installed.  A board is a
kernel image, built with each release, and, where the board needs one, a
board extension:

* `pc` and `apple`: none.  Their modules and firmware stay in `/usr`,
  and nothing changes for the machines that run bunix today.
* `rpi4`: Raspberry Pi's boot files (below), the Pi's Wi-Fi firmware,
  and the Wi-Fi driver as a module.  Everything needed to find `/usr`
  (SD, USB, the PCIe USB controller) is built into the kernel.
* `orin`: NVIDIA's modules, their firmware, and NVIDIA's closed
  libraries for the display and the desktop.

Closed files of a board's maker are only ever in its board extension,
never in the `/usr` every machine runs.

## How a machine gets and keeps its board

* **Updates.**  Each board is a sysupdate feature (`board-rpi4.feature`)
  with transfers for its kernel image and its extension.  The
  architecture's first board (`pc`, `apple`) is the feature enabled by
  default, so a machine installed before boards keeps updating as it
  does.  Kernel images are downloaded as `bunix_<v>.<board>.efi` and
  written to the ESP as `bunix_<v>.efi`, as now: a `+` in that name is
  systemd-boot's count of tries, so the board's name is not put there.
* **Choosing.**  The installer takes the board from the device tree's
  `compatible` (`raspberrypi,4-model-b`, `nvidia,p3768-0000+p3767-0005`),
  and falls back to the architecture's first board, which the arm64
  virtual machine, with no device tree of its own, gets.  The live image
  is one per board.

## Modules from an extension

What every extension that brings kernel modules needs, a board's or an
owner's (`docs/owner-signing.md`).

* **Loaded late.**  `systemd-sysext` merges extensions after udev has
  gone over the machine's devices once, so udev's first pass finds no
  driver for a device whose module is in an extension.  After the
  merge, `systemd-sysext.service.d/bunix.conf` has udev go over every
  device again as if each had just appeared (`udevadm trigger
  --action=add`, then `udevadm settle`), and makes the device nodes of
  the modules it brings (`kmod static-nodes`).  Nothing that `/usr`,
  `/var` or the root file system needs may be in an extension.
* **One index.**  kmod finds modules through one set of index files in
  `/usr/lib/modules/<release>/` (`modules.dep`, `modules.alias`, ...).
  Laid over each other, the extensions' and `/usr`'s would hide one
  another: the last one wins, and the others' modules are never loaded.
  So an extension carries modules and no index (its build refuses one),
  and after the merge a service runs `depmod` for the running kernel
  into a directory in memory laid over `/usr/lib/modules/<release>/`.
  The index only says where a module is; the kernel still checks each
  module's signature as it loads it.

## Boot files

What a machine starts before systemd-boot.  bunix does not update them
in place without a way back: a broken U-Boot never reaches systemd-boot,
which counts the tries of a kernel image and goes back to the one before.

* **rpi4.**  The Pi's own firmware starts from the first partition:
  `start4.elf`, `fixup4.dat`, `config.txt`, the device trees and
  overlays, and U-Boot as `kernel8.img`, which starts systemd-boot.
  The firmware, not the kernel image, gives the kernel its device tree,
  with what it fills in (memory, the MAC address, the serial port) and
  the overlays `config.txt` names.  The Pi's firmware has its own A/B:
  `autoboot.txt` with `tryboot_a_b=1` starts the other of two boot
  partitions once, and keeps it only if the system says it worked.  So
  a disk for `rpi4` has two small boot partitions; an update writes the
  release's boot files to the one that is not running, for one try.
* **orin.**  None.  The module's own UEFI firmware, in its QSPI flash,
  starts systemd-boot, and gives the kernel the device tree of the r39
  release, which NVIDIA's kernel is built for.  The firmware is the
  owner's to flash, with NVIDIA's SDK Manager.
* **apple.**  As now (aura's stage 2 on the ESP, which is not yet
  updated with the system: `docs/nix-usr-system.md`, "Open").

## What holds on each board

```
           /usr checked   modules signed, lockdown   boot verified
pc         yes            yes                        Secure Boot (shim)
apple      yes            no                         no
rpi4       yes            no                         no
orin       yes            no                         no
```

arm64's kernels have neither lockdown nor signed modules
(`nix/boot/linux/aarch64.config` says why: the kernel would differ from
build to build), and an arm64 machine has no shim.  There, root can
replace the kernel image on the ESP and have its own kernel started at
the next boot; boards do not change that.

## Choices not taken

* **A `/usr` per board**: an update stream, an image and a test run per
  board, for what is a kernel and a few files.
* **The modules of `pc` and `apple` in a board extension too**, so every
  board looked the same: every machine would then depend on an
  extension being merged in time to have a network, and machines
  updating from today's releases would have to be moved over first.
* **One live image for every arm64 board**: the Pi's boot partition and
  the Orin's differ, and a stick is written for one machine anyway.

## Steps

Each step reviewed before the next.

1. This document and `docs/owner-signing.md`.
2. Boards: features, the default one, the installer's choice, modules
   from an extension (the second udev pass, the index).  `pc` and
   `apple` only; nothing a machine does changes.
3. **rpi4**: its kernel, its board extension, the Pi's A/B boot
   partitions, its live image.  QEMU's `raspi4b` for a first start,
   then the Pi.
4. **orin**: NVIDIA's kernel and modules (built with clang if they allow
   it, else gcc), its board extension, its live image; first on the
   serial console, then the display and the desktop.
