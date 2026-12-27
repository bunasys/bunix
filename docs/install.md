# Installing bunix

What `bunix-install` (`nix/images/system/usr/bin/bunix-install`) does to
a disk, on a PC and on a Mac.  How a Mac is started for it, and what it
takes for a Mac to start bunix from its disk, is in
`docs/nix-usr-system.md` ("On a Mac", "A Mac starts from its disk").

## One way onto a disk

`bunix-install <directory>` runs on a system started in memory, and
installs the version whose files the directory has, as a release has
them (`nix/images/update.nix`): into free space, into an existing
partition it deletes, in place of an earlier bunix or another Linux
system, or onto a whole disk.  This is also the way to dual-boot with
Windows or macOS.

- **On a PC**, the system in memory is the live stick of a release
  (`bunix-x86-64-live.img`, `nix/images/live.nix`), which has the files
  on it: `bunix-install /run/bunix/medium/install`.
- **On an Apple Silicon Mac**, it is the system `tools/boot-mac.sh`
  starts over USB, given a directory of a release's files.  Nothing of
  Apple's is offered for deletion, and the whole disk is not offered:
  a Mac does not start without Apple's partitions.

The disk of `nix/images/disk.nix` is for virtual machines: it has bunix
alone, and no root partition until the first boot makes one.

Both machines start bunix by EFI (a Mac's is U-Boot's), and get the same
system, which updates itself the same way (docs/updates.md).

## Dual-boot with Windows

1. In Windows, shrink C: in Disk Management to leave free space: at least
   about 14 GB, 30 GB or more to be comfortable. bunix-install does not
   resize file systems.
2. Write `bunix-x86-64-live.img` to a USB stick, start the PC from it and
   run `bunix-install /run/bunix/medium/install`. It lists the disks,
   then the places on the chosen disk (free stretches, partitions, the
   whole disk) and marks the ones too small. Deleting a partition or
   erasing a disk has to be confirmed by typing its name.
3. **bunix starts first**: where the ESP's default loader
   (`EFI/BOOT/BOOTX64.EFI`) is Windows', bunix-install leaves it alone,
   puts bunix's in `EFI/bunix/`, and adds a firmware boot entry "bunix"
   first in the firmware's boot order.  Windows starts from the
   firmware's boot menu (F12, F11, Esc, ...).  systemd-boot's menu lists
   only bunix and stays hidden (hold Space while booting to see it):
   Windows never starts through systemd-boot, so BitLocker sees no change
   in its boot chain.

Nothing outside the chosen place, and free space right after it, is
written, except on the ESP: `EFI/bunix/`, bunix's kernel images in
`EFI/Linux/` (where the ESP has room for them), and `loader/loader.conf`
if there is none; and the firmware's boot entries named "bunix".
`tools/install-test.sh` (x86_64) checks that the "Windows" partitions,
their lines in the partition table, and Windows' loader are unchanged.

## The partitions

| Partition | Size | Why |
| --- | --- | --- |
| ESP | 1 GiB, only if the disk has none | firmware's boot partition |
| XBOOTLDR | 1 GiB, only if the ESP has less than 256 MiB free | the kernel images (about 105 MiB each, two kept). A Windows ESP is 100 MB, too small; systemd-boot and sysupdate use XBOOTLDR when there is one |
| `/usr` slot A: data, verity, signature | 2 GiB, 32 MiB, 1 MiB | this release |
| `/usr` slot B: the same three | | empty (named `_empty`), for the next update |
| root | the rest (at least 8 GiB) | ext4, named `bunix-root`: /etc, /var, /home |

Seven partitions, eight or nine with an XBOOTLDR or a new ESP. Most of
them come from the A/B update scheme: each `/usr` slot is three
partitions (the erofs data, its dm-verity hash tree, and the signed root
hash), because that is how the UAPI Discoverable Partitions
Specification describes a verified `/usr`.

They are created with `sfdisk` at exact positions inside the chosen place,
so nothing lands in some other free stretch of the disk. The root partition
is created by the installer, not on first boot as with the disk image:
systemd-repart in the initrd would put it in whatever free space it found.
What systemd-repart still does, at every boot, is grow the root partition
into free space right after it, so the installer gives it that space
already.  Before the first boot, `/usr` as written is read back through
dm-verity against the hash the kernel image names: a damaged stick or
file stops the install there.

## The system and its user

After the place, and before anything on the disk changes, the installer
asks:

- **Desktop or console**, where the files have the desktop extension
  (`desktop_<release>.<architecture>.raw`; the live stick has it).  A
  desktop install copies it to `/var/lib/bunix/extensions/`, where an
  update would put it, and turns its sysupdate feature on, so the first
  boot shows the login screen and updates bring the extension's next
  versions.  A console install leaves both out; `bunix ext enable
  desktop` adds the desktop later.
- **The computer's name**, written to `/etc/hostname`: one DNS label,
  starting with a letter.  networkd sends it to the DHCP server, so the
  router lists the machine by it.
- **The time zone**, as IANA names it (`Asia/Amman`):
  `/etc/localtime` links to its file in `/usr/share/zoneinfo`, as
  `timedatectl set-timezone` would.  A name tzdata does not list stops
  the installer before the disk changes.
- **Your name, user name, shell (bash or fish) and password.**  The
  account is created on the new root file system: first the system's own
  accounts, as the first boot would make them (`systemd-sysusers --root`,
  from the live system's `/usr`, the same as the installed one's), then
  the person's with `useradd --prefix`, in `wheel`, so run0 and polkit
  let them administer the machine.

Root gets a random password, locked: nobody logs in as root, and the
console shows a login prompt (console-shell opens root's shell only while
nobody has a password hash at all, as on the live system).

## Secure Boot

The live stick and what bunix-install puts on a PC's ESP start through
shim, signed by Microsoft: shim, systemd-boot signed with bunix's Secure
Boot key beside it, MokManager, and `bunix.cer`, the key's certificate.
A PC that does not know bunix's key stops in MokManager at the first
start: choose "Enroll key from disk", then `EFI/bunix/bunix.cer` (on a
disk of bunix's own, `EFI/BOOT/bunix.cer`). Nothing queues the key from
the installer: the system has no mokutil.  Some newer PCs ship with
Microsoft's third-party UEFI certificate turned off, and shim needs it;
turn it on in the firmware's settings.  A Mac has no Secure Boot, and its
ESP gets systemd-boot alone.

Found on real hardware: the firmware may not pass a boot entry's options
to the program it starts, and without them shim starts `grubx64.efi`
beside itself.  So systemd-boot is there under that name.

## Limits

- **One root partition by its name.** The kernel image asks for the root
  partition by name, `bunix-root`, on whatever disk it is.  The
  installer refuses to leave a second partition of that name on the
  disk it installs to; other disks it does not look at.
- **One bunix per disk.** The initrd and systemd-boot take the first
  partition of each type they find on the disk, so the installer refuses
  a disk that already has a root, XBOOTLDR or `/usr` partition, unless it
  is being replaced or the whole disk is erased.
- **Replacing a system is a guess.** The installer offers "the earlier
  bunix" (the root, XBOOTLDR and `/usr` partitions, when a `/usr`
  partition is named `bunix_<version>`) and "the Linux system" (every
  partition of a Linux type: root, home, swap, LVM, RAID, LUKS...), on GPT
  disks. It reads only the partition table, so two Linux systems on one
  disk look like one. Before deleting anything it lists each partition and
  warns about encrypted, LVM and RAID partitions (which may reach over
  other disks), partitions whose space it will not use, and other systems'
  boot files that stay; the disk's name must be typed to go on.
  Partitions in use (mounted, swap on, unlocked) stop it. On a shared ESP
  an old systemd-boot's `loader/loader.conf` is kept as
  `loader.conf.before-bunix` and replaced by bunix's, with `default
  bunix_*`, so that old entries do not become systemd-boot's default.  An
  earlier bunix's `EFI/bunix/` and firmware entries are replaced.  The
  installer's last words say whether bunix now starts first, or when the
  firmware starts this disk.
- **Clock.** Windows keeps the hardware clock in local time, bunix in UTC;
  `timedatectl set-local-rtc 1` in bunix makes them agree.

## `Failed to resolve $BOOT: Required key not available`

`bunix update` fails with this after an installer up to 0.5.6's put
bunix onto a used disk: it left the disk's old data behind the 4 KiB
signature of `/usr`, and systemd then mounts no boot partition.  The
system starts all the same.

This fills what follows the signature with zeros, in the signature
partitions of the disk bunix runs from.  Paste it into a root shell
(`run0 bash`), and restart after it:

```
(
set -eu
disk=/dev/$(lsblk -ndo PKNAME "$(findmnt -no SOURCE /)")
type=$(systemd-id128 -u show --value usr-verity-sig)
for partition in $(lsblk -nrpo NAME,PARTTYPE "$disk" | awk -v type="$type" '$2 == type { print $1 }'); do
  blocks=$(($(blockdev --getsize64 "$partition") / 4096))
  # from the second block on: the first is the signature
  dd if=/dev/zero of="$partition" bs=4096 seek=1 count=$((blocks - 1)) conv=fsync
done
)
```

The same message comes on a disk with several EFI system partitions, if
bunix's is not the first: systemd looks at the first alone.  Later
installers write bunix's into `/etc/fstab`.  On an installed system this
does it, in a root shell (`run0 bash`), before a restart:

```
(
set -eu
if grep -qs '[[:space:]]/boot[[:space:]]' /etc/fstab; then echo "/etc/fstab has a /boot already"; exit 1; fi
# the ESP bunix was started from, as systemd-boot told the system
started_from=$(tail -c +5 /sys/firmware/efi/efivars/LoaderDevicePartUUID-4a67b082-0a4c-41cf-b6c7-440b29bb8c4f | tr -d '\0' | tr A-F a-f)
esp=/dev/disk/by-partuuid/$started_from
[ -b "$esp" ]
# kernel images are on a partition named bunix-boot, if the disk has one
disk=/dev/$(lsblk -ndo PKNAME "$esp")
boot=$(lsblk -nro PARTUUID,PARTLABEL "$disk" | awk '$2 == "bunix-boot" { print $1 }')
options=umask=0077,nosuid,nodev,noexec,nofail,x-systemd.automount,x-systemd.idle-timeout=2min
echo "PARTUUID=${boot:-$started_from} /boot vfat $options 0 0" >> /etc/fstab
[ -z "$boot" ] || echo "PARTUUID=$started_from /efi vfat $options 0 0" >> /etc/fstab
)
```

## Tests

```
tools/install-test.sh
BUNIX_ARCHITECTURE=x86_64 tools/install-test.sh
tools/secure-boot-test.sh
```

`tools/install-test.sh` installs in a virtual machine, from memory on
the Mac and from the live stick on the x86_64 builder
(`tools/test-machine.sh`): onto a whole used disk with the desktop, and
onto a disk laid out as a Mac's, with 4096-byte sectors, replacing an
earlier Linux; on x86_64 also onto a disk laid out as a PC's with Windows
and bunix 0.4.0, whose earlier bunix it replaces.  Then it starts each
disk and checks it over SSH.  `tools/secure-boot-test.sh` starts the live
stick with Secure Boot on, through shim, installs onto an empty disk, and
starts that disk the same way, on the x86_64 builder.
