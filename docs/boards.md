# Boards: a kernel per kind of machine

How bunix runs on machines that need more than every machine gets: a
kernel of their own (a Raspberry Pi 4, a Jetson Orin Nano), or drivers
only they have a use for (a Mac with an Intel processor). The general
design stays: a read-only `/usr` checked by dm-verity, A/B slots,
systemd-sysupdate, unified kernel images and system extensions
(`docs/updates.md`). How a machine's owner signs their own kernel,
modules or `/usr` is `docs/owner-signing.md`.

Status: design, written 2026-12-15, `apple-intel` added 2026-12-26.  Of
it there is what "Steps" 2 names, and an `apple-intel` extension with
the fans' service and the Wi-Fi's driver; no board is chosen or updated
as one yet.

Terms used here:

* **kernel image**: the unified kernel image on the ESP -- the kernel,
  its initrd and its command line in one signed file.  "Kernel" alone is
  the kernel inside it.
* **board**: a kind of machine bunix builds something for: a kernel, a
  board extension, or both.
* **board extension**: a system extension of one board, built and signed
  with each release, as the desktop extension is.

## The problem

Today a release has one kernel per architecture: its image, modules and
firmware are in `/usr` (`nix/images/system.nix`), and the kernel image
carries `usrhash=`, so it starts that one `/usr` and no other.  Three
machines do not fit:

* A Raspberry Pi 4's Cortex-A72 cannot use 16K pages, which the arm64
  kernel has for Apple Silicon.  It needs a 4K kernel, and Raspberry
  Pi's boot files and U-Boot before systemd-boot.
* A Jetson Orin Nano's display works only with NVIDIA's kernel and its
  out-of-tree modules (nvdisplay, nvgpu) and closed libraries.
* An Intel Mac runs the PC's kernel, but its screen, battery, trackpad,
  Wi-Fi and fans need drivers no other PC has a use for.

None of it belongs in the `/usr` every machine of the architecture runs.

Not this design's to fix: a Raspberry Pi 4 has no verified boot, and a
Jetson Orin's Secure Boot means burning fuses with NVIDIA's tools, which
cannot be undone.

## The boards

```
pc              x86-64   today's kernel; no board extension
apple-intel     x86-64   pc's kernel; a board extension
apple-silicon   arm64    today's kernel, 16K pages; no board extension;
                         the arm64 virtual machine too
rpi4            arm64    Aurora's source, 4K pages, BCM2711 built in;
                         a board extension
orin            arm64    NVIDIA's (JetPack 7.2.1, L4T r39.2.1, Linux
                         6.8.12), 4K pages; a board extension
```

A machine has one board, chosen when bunix is installed.  A board is a
kernel image, its own or another board's, and, where the board needs
one, a board extension, both built with each release:

* `pc` and `apple-silicon`: none.  Their modules and firmware stay in
  `/usr`, and nothing changes for the machines that run bunix today.
* `apple-intel`: modules of `pc`'s own kernel build ("The Intel Macs",
  below).
* `rpi4`: Raspberry Pi's boot files (below), the Pi's Wi-Fi firmware,
  and the Wi-Fi driver as a module.  Everything needed to find `/usr`
  (SD, USB, the PCIe USB controller) is built into the kernel.
* `orin`: NVIDIA's modules, their firmware, and NVIDIA's closed
  libraries for the display and the desktop.

Closed files of a board's maker are only ever in its board extension,
never in the `/usr` every machine runs.

## The Intel Macs

`apple-intel` is the first board with an extension, as it needs the
least: the kernel image, the boot files and the installer's disk are
`pc`'s.  The first machine is a MacBookPro10,1 (15-inch, early 2013),
where 0.5.6 was found to have no driver for:

```
the screen's GPU (GeForce GT 650M)     nouveau
which GPU has the screen; brightness   apple-gmux
battery                                sbs, sbshc (ACPI_SBS)
trackpad                               bcm5974
fn and media keys                      hid-apple
fans, temperatures, keyboard light     applesmc
Wi-Fi (BCM4331)                        b43, bcma
camera, SD card, Thunderbolt           uvcvideo, sdhci-pci, thunderbolt
```

The battery's driver is what its ACPI tables point to, not yet tried.

* **One kernel build, split in two.**  The modules are signed with a key
  each kernel build makes and throws away, and a kernel takes only its
  own build's (`nix/boot/linux/x86_64.config`).  So `pc`'s kernel is
  built with these modules too, `/usr` leaves them out by a list, and
  the board extension has what is on it.  A PC downloads none of them.
  An extension already leaves out every path `/usr` has
  (`nix/images/extension-parts.sh`), so the list is in one place.
* **What cannot be a module** is in every PC's kernel: the choice
  between two GPUs (`CONFIG_VGA_SWITCHEROO`), which does nothing on a
  machine without them.
* **What is of use to other PCs** goes to `pc`, not here: a CPU governor
  that sets the speed (the default configuration's, `userspace`, waits
  for a program to), the console's 16x32 font, which the kernel takes on
  a large screen, and the drivers of cameras, SD cards and Thunderbolt.
* **The boot picture's background.**  systemd's stub draws light grey
  around the picture where the firmware is Apple's, and the picture is
  made for black.  The stub is in every kernel image, so the change
  (black everywhere) is a patch to the systemd every machine has.
* **The fans** need more than their driver: left to the Mac's own
  controller they can stay slow while the processor gets hot.  The
  extension has `mbpfan`, a service that sets them by its temperature.
* **As it is now.**  `bunix ext enable apple-intel` turns the extension
  on, on x86-64 only.  It has `mbpfan`, and one driver, the Wi-Fi's
  (`apple_intel_modules` in `nix/boot.nix` is the list).  `applesmc` is
  still in every PC's `/usr`.
* **Wi-Fi's driver** is `b43`, the kernel's own.  Broadcom's `wl` is
  said to be faster and steadier on this chip.  But it is closed code of
  2015 that bunix would have to sign for its kernel, and it has flaws an
  access point can use that nobody fixes (CVE-2019-9501, CVE-2019-9502).
  `b43` has no 5 GHz on this chip: the Mac sees 2.4 GHz networks only.
* **Wi-Fi's firmware** is Broadcom's, and not bunix's to hand out.  Its
  owner puts it in `/var/lib/vendorfw/b43`, once ("The Wi-Fi's firmware",
  below).

### The Wi-Fi's firmware

On the Mac, with a cable for the network, and Nix (`bunix tools add nix`).
Broadcom's files are downloaded and taken apart on the machine:

```
NIXPKGS_ALLOW_UNFREE=1 nix build --impure --out-link b43-firmware nixpkgs#b43Firmware_6_30_163_46
run0 mkdir -p /var/lib/vendorfw
run0 cp -rL --no-preserve=mode $PWD/b43-firmware/lib/firmware/b43 /var/lib/vendorfw/
run0 bunix ext enable apple-intel
```

Then restart: a driver that was loaded before its firmware was there does
not ask again.  Updates leave the files alone.

## How a machine gets and keeps its board

* **Updates.**  Each board is a sysupdate feature (`rpi4.feature`),
  named as its extension, as `bunix ext` has it,
  with transfers for its kernel image and its extension;
  `apple-intel.feature` has the extension's only, and `pc`'s stays
  on beside it for the kernel image.  The architecture's first board
  (`pc`, `apple-silicon`) is the feature enabled by
  default, so a machine installed before boards keeps updating as it
  does.  Kernel images are downloaded as `bunix_<v>.<board>.efi` and
  written to the ESP as `bunix_<v>.efi`, as now: a `+` in that name is
  systemd-boot's count of tries, so the board's name is not put there.
* **Choosing.**  The installer takes the board from the device tree's
  `compatible` (`raspberrypi,4-model-b`, `nvidia,p3768-0000+p3767-0005`),
  or on x86-64 from the firmware's DMI tables (`Apple Inc.`),
  and falls back to the architecture's first board, which the arm64
  virtual machine, with no device tree of its own, gets.  The live image
  is one per kernel image: `apple-intel` is installed from `pc`'s.  The
  installer has no board extension to copy from it yet; whether the
  stick carries it, or the first update brings it, is open.

## Modules from an extension

What every extension that brings kernel modules needs, a board's or an
owner's (`docs/owner-signing.md`).

* **Loaded late.**  `systemd-sysext` merges extensions after udev has
  gone over the machine's devices once, so udev's first pass finds no
  driver for a device whose module is in an extension.  After the
  merge, `systemd-sysext.service.d/bunix.conf` has udev go over the PCI
  devices again as if each had just appeared (`udevadm trigger
  --action=add`).  Devices on other buses, and the device nodes of the
  modules an extension brings (`kmod static-nodes`), are to be added
  with the first module that needs them.  Nothing that `/usr`, `/var` or
  the root file system needs may be in an extension.
* **One index.**  kmod finds modules through one set of index files in
  `/usr/lib/modules/<release>/` (`modules.dep`, `modules.alias`, ...).
  Laid over each other, the extensions' and `/usr`'s would hide one
  another: the last one wins, and the others' modules are never loaded.
  So an extension carries modules and no index.
  A board's modules are of the kernel's own build, which makes the index
  while it has them all (`nix/boot/linux.sh`): `/usr`'s names them too,
  and they are found once the extension is there.  Without it, the
  device has no driver, and `modprobe` says that the file is missing.
  The extension's build refuses modules of another build than the
  system's kernel (`nix/images/extension-parts.sh`).
  Modules of another build, an owner's or NVIDIA's, are in no index.
  They need one made on the machine: after the merge a service runs
  `depmod` for the running kernel into a directory in memory laid over
  `/usr/lib/modules/<release>/`.  Not built yet.
  The index only says where a module is; the kernel still checks each
  module's signature as it loads it.
* **Firmware its owner adds.**  The kernel looks where it is told before
  it looks in `/usr`, so of `/var/lib/vendorfw` it is told of the
  directories a board's drivers ask for, and no others
  (`usr/lib/bunix/owner-firmware`; `b43` is the only one yet).  It is
  told before the merge: udev may load a driver as soon as its module is
  there, and a driver asks for its firmware once.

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
* **apple-silicon.**  As now (aura's stage 2 on the ESP, which is not yet
  updated with the system: `docs/nix-usr-system.md`, "Open").

## What holds on each board

```
                /usr      modules signed,            boot verified
                checked   lockdown
pc              yes       yes                        Secure Boot (shim)
apple-intel     yes       yes                        no
apple-silicon   yes       no                         no
rpi4            yes       no                         no
orin            yes       no                         no
```

An Intel Mac of 2013 has no Secure Boot; those with a T2 chip are not
looked at yet.

arm64's kernels have neither lockdown nor signed modules
(`nix/boot/linux/aarch64.config` says why: the kernel would differ from
build to build), and an arm64 machine has no shim.  There, root can
replace the kernel image on the ESP and have its own kernel started at
the next boot; boards do not change that.

## Choices not taken

* **A `/usr` per board**: an update stream, an image and a test run per
  board, for what is a kernel and a few files.
* **The modules of `pc` and `apple-silicon` in a board extension too**,
  so every board looked the same: every machine would then depend on an
  extension being merged in time to have a network, and machines
  updating from today's releases would have to be moved over first.
* **A kernel of `apple-intel`'s own**: its signed modules would fit no
  other build, so the extension would have to carry every module a Mac
  uses, the wired network's too, and each release would build and test
  a second x86 kernel, for drivers that are modules anyway.
* **One live image for every arm64 board**: the Pi's boot partition and
  the Orin's differ, and a stick is written for one machine anyway.

## Steps

Each step reviewed before the next.

1. This document and `docs/owner-signing.md`.
2. `pc`: the governor, the console's font, the boot picture's
   background.
3. **apple-intel**: modules from an extension (the second udev pass, the
   index), then its extension, turned on by hand and tried on the
   MacBookPro10,1.
4. Boards as features: the default one, the installer's choice.
   Nothing a machine without a board extension does changes.
5. **rpi4**: its kernel, its board extension, the Pi's A/B boot
   partitions, its live image.  QEMU's `raspi4b` for a first start,
   then the Pi.
6. **orin**: NVIDIA's kernel and modules (built with clang if they allow
   it, else gcc), its board extension, its live image; first on the
   serial console, then the display and the desktop.
