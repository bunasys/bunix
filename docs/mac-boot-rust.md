# A Mac's boot loader of our own, in Rust

Today a Mac starts bunix through two programs that are not ours: aura
(Aurora's m1n1) and U-Boot ("A Mac starts from its disk" in
`docs/nix-usr-system.md`).  This is the plan to replace both with one
written here, in Rust with no standard library, that ends where every
other bunix machine starts: UEFI, then systemd-boot.

The first Mac is the 13-inch MacBook Pro M1 (J293, t8103).  Others come
after it works there.

## What Apple starts, and what is left to us

A Mac checks every stage before it runs it.  Only the last one in this
table may be anyone's:

| Stage | Where it is | Whose |
| --- | --- | --- |
| SecureROM | the chip | Apple's, fixed |
| LLB / iBoot1, the system firmware | NOR flash | Apple's, signed |
| LocalPolicy: what a volume group may start | iSCPreboot | Apple's format, written by `bputil` in Recovery |
| iBoot2, the coprocessors' firmware (AOP, DCP, SMC, ANS, ...), the Apple device tree (ADT) | the stub container's Preboot volume | Apple's, signed and personalized for this one Mac |
| The "custom kernel": one Mach-O | the stub container's Preboot volume | **ours**, once the owner enrols it in Recovery (Permissive Security, `kmutil configure-boot`) |

So the stub container does not go away.  It holds iBoot2 and the
firmware the coprocessors run, and its version decides what that
firmware is (issue aurora-silicon/linux#3378 is about exactly that: the
J293 has 13.5's).  Making the stub is a separate piece of work, an
installer run from macOS; it is a track of its own below.

Everything from the custom kernel on is ours to write.

## The chain, now and when this is done

```
now                                    when this is done
---                                    -----------------
Apple's stages                         Apple's stages
  -> aura, Stage 1 (enrolled)            -> our Stage 1 (enrolled, Rust)
  -> stage2.bin on the ESP:              -> our Stage 2 on the ESP (Rust):
       aura again (Stage 2),                  the Mac's hardware set up,
       device trees, U-Boot                   a device tree for Linux,
                                              UEFI
  -> systemd-boot                        -> systemd-boot
```

Each phase below replaces one part and leaves the rest as it is, so the
Mac starts at the end of every phase.

## The three programs

**Stage 1**, the Mach-O the Mac is told of.  Changing it means going
into Recovery and enrolling it again, so it is kept small and changed
rarely.  It brings up the CPU (its per-chip settings, the MMU and
caches), reads what iBoot handed over (the boot arguments and the ADT),
finds the ESP whose id it was made with, loads Stage 2 from it, and
starts it.  It also waits a moment on USB for another computer, as aura's
does, so a broken Stage 2 can always be replaced from outside.

**Stage 2**, a file on the ESP, replaced like any other file.  It does
what aura's Stage 2 does now: makes the device tree Linux is given from
the one the kernel built and from what the ADT says of this Mac (memory
the firmware keeps, the DARTs, the display the firmware left on, the
firmware regions of macOS 27's AOP), and starts the other CPUs.  aura's
`kboot.c` is 15,000 lines for every Mac it knows; for one chip it is a
small part of that.

**UEFI**, at the end of Stage 2.  What systemd-boot and the kernel's EFI
stub need, and no more:

- the memory map, from the device tree;
- the screen, as the Graphics Output Protocol, from the framebuffer the
  firmware left on (the device tree's `simple-framebuffer`);
- the disk, as Block I/O: NVMe, which on a Mac is behind its ANS
  coprocessor, so first RTKit (the mailbox protocol of Apple's
  coprocessors) and SART (which memory ANS may reach);
- the ESP's FAT file system, as the Simple File System protocol;
- loading and starting a PE image (systemd-boot, the kernel);
- the device tree as a configuration table (EBBR);
- variables (systemd-boot keeps its default in one) in a file on the
  ESP, since a Mac has no NVRAM that is ours;
- later, the keyboard, for the boot menu: on the J293 it is on SPI.

The UEFI part knows nothing of Macs.  Everything Apple-shaped comes to it
through the device tree and its drivers (ANS, the SPI keyboard).  That
way the same program, with virtio drivers in place of the Mac's, starts
the disks of the tests in QEMU, where U-Boot does now (`u-boot-qemu` in
`boot.nix`).

## Phases

### 1. UEFI in place of U-Boot

aura's Stage 2 starts U-Boot as it would a Linux kernel: an arm64 Image
header, the device tree's address in `x0` (`compose_stage2.py`, which
`nix/boot/mac-stage2.sh` runs, checks the header and nothing else).  Our
UEFI program goes there with the same header.  aura still does the
hardware.

Done when the J293 starts systemd-boot and bunix from its own disk with
`stage2.bin` made of aura and our program, and the QEMU tests start
their disks with it in place of `u-boot-qemu`.

### 2. Stage 2 in place of aura's

Our Stage 2 takes aura's place in `stage2.bin`: it reads the ADT, makes
the device tree for t8103, sets up what aura sets up for that chip, and
goes on into the UEFI part of phase 1, in the same program.

Done when the J293 starts bunix with no aura in `stage2.bin`, and
everything that works now still does (screen, keyboard, disk, Wi-Fi,
sound, Touch Bar).

### 3. Stage 1 in place of aura's

Our Stage 1 is what the Mac is told of.  `tools/mac-stage1.sh` writes
the ESP's id into ours, and the enrolment scripts it makes stay the same.

Done when the J293, enrolled with ours, starts bunix by itself, and
`way-back.sh` still puts aura's back.

### Beside these: the stub, from an installer of our own

A command run from macOS (`curl ... | sudo sh`, as Asahi's is), from
Asahi's installer and the Python engine Aurora built on it
(`aurora-silicon/omarchy-mac-installer`, `Engine/`), which already makes
stubs from macOS 26's restore images.  It shrinks macOS, makes the stub
from the firmware version we choose (27.2 first), puts bunix's
partitions and our Stage 1 on the disk, and leaves the rest to Recovery.
No signed app is needed: what has to be signed is Apple's, and the
owner's password in Recovery is what allows the rest.

## How it is worked on

The Mac does not have to be enrolled with anything new to try a Stage 2
or a UEFI program.  aura's Stage 1 waits on USB, and `tools/boot-mac.sh`
already hands it a kernel that way; aura's `proxyclient/tools/chainload.py`
hands it a whole program instead, and `boot-mac.sh` is to get a way of
using it for a `stage2.bin` of ours.  Nothing on the Mac changes, and the
next start is the old one.

QEMU's `virt` machine tries the UEFI part before a Mac does, with the
tests that start disks with `u-boot-qemu` now (`tools/install-test.sh`,
`tools/update-test.sh`).

The code is Rust for `aarch64-unknown-none`: `core` and `alloc`, no
`std`.  It is built here like every other package, by `nix/cargo.sh`
with its crates pinned and none downloaded; the toolchain needs that
target's `core` built (or shipped) for it.

## What this is not

- Not a way past Apple's stages.  The Mac starts only what its owner has
  allowed in Recovery, and only from a stub that Apple signed for it.
- Not Secure Boot.  A Mac checks the stages that are Apple's, and Stage 1
  is allowed by its owner, not by a key.  shim and the keys of
  `docs/nix-usr-system.md` stay x86's.
- Not M4 and later, at first.  There the custom kernel runs under
  Apple's page-table monitor (SPTM) and not as the hypervisor level
  M1 to M3 give it, which aura handles with much more of its code.

## Open questions

- How much of aura's Stage 2 is needed for the J293 alone, and how much
  of it is per-chip settings copied from macOS that we would carry as
  data and not as code.
- Whether the UEFI part reads the disk through ANS itself, or Stage 2
  leaves ANS started for it.  aura now leaves ANS stopped for U-Boot to
  start (`nvme.c`).
- Where variables are kept, and whether systemd-boot needs any beyond
  its own.
- The licence of what is ported.  m1n1 is MIT.  aura is m1n1's MIT code
  plus Aurora's own, which is GPL-2.0-only (its `docs/licensing.md`), as
  is U-Boot.  Code ported from either GPL part makes ours GPL-2.0-only;
  learning the hardware from them and writing ours anew does not.  To be
  decided before phase 2, which is where most of the porting is.
