# A graphical bunix: from boot to install

The desktop extension as Nix builds it, and the plan for a bunix used
graphically from the first screen to the end of the install.

## The desktop extension

The desktop extension (`nix/images/desktop.nix`, its packages in
`nix/desktop.nix`) was built in four steps, for both architectures:

1. **First pixels** (done): Mesa, libinput and seatd, the text stack
   (FreeType, Fontconfig, HarfBuzz, FriBidi, cairo, pango), the fonts
   (Noto, its symbol fonts, and the Arabic fonts) and niri.  `tools/desktop-test.sh`
   merges the extension, checks which fonts the generic names are, in
   English and Arabic, starts niri, and has it take a picture of its
   screen.
2. **The shell** (done): Qt 6, Quickshell, DMS, greetd and dms-greeter,
   accountsservice, the session bus of a user, and PipeWire, whose
   library Quickshell links (DMS's interface will not load without it).
   `tools/desktop-test.sh` brings up the login screen, types a name and
   password on the machine's keyboard, and checks that the person's
   session comes up with DMS.
3. **Sound** (done): WirePlumber, which routes PipeWire's sound, with
   Lua 5.5 for its policy; alsa-utils, whose alsactl keeps the cards'
   volumes; and the arm64 kernel's sound drivers, built in: a Mac's
   (macaudio, its codecs and amplifiers, the AOP's microphones),
   virtio's and USB's.  `tools/desktop-test.sh` gives the machine a sound
   card and plays a sound through the person's PipeWire.  PipeWire now
   starts with each session, not when a program first asks for sound:
   `nix/desktop/wireplumber.sh` says so, since a change to
   `pipewire.sh` would rebuild Quickshell; that script's comment, which
   still speaks of the sockets alone, is corrected with PipeWire's next
   version.
4. **The terminal and AppImages** (done): Alacritty, and FUSE -- the
   arm64 kernel's, built in; libfuse 3 with fusermount3, set-user-id in
   the extension; and libfuse 2, for the AppImages made with it -- so
   that an AppImage runs.  The extension is in releases
   (`sysupdate.d/54-desktop.transfer`, `desktop.feature`,
   `tools/publish.sh`).
   `tools/desktop-test.sh` opens Alacritty in the person's session, and
   has them mount a FUSE file system and read it.

`bunix-install` asks *desktop or console* when the version's files
have the extension (`desktop_<release>.<architecture>.raw`, as a release
has it): a desktop install puts it where an update would, and enables
it, so that the first boot shows the login screen.
`tools/install-test.sh` installs one of its two disks with the desktop
and starts it.

What it has, and does without:

- **No GTK 4**, libadwaita, gtk4-layer-shell or graphene (gdk-pixbuf
  is there for a Touch Bar's tiny-dfr), and Alacritty for a terminal.
  GTK 3 is there for the desktop portal's backend alone
  (docs/flatpak.md); nothing of the rest needs GTK.
- **No browser.**  Hudhud was in the extension, and is not any more
  (2026-12-03): a person brings the browser they want.  It is built in
  its own repository since, bunasys/hudhud.
- **Noto Serif for serif**, before Noto Naskh Arabic, which carries
  Latin letters too, and would draw English serif text in them
  (`files/fontconfig/58-bunix-fonts.conf`).  Arabic serif text is
  Naskh's.  And Kawkab Mono for Arabic in monospace, before Noto Sans
  Arabic, a proportional face.
- **Both architectures.**  On a Mac, Mesa's asahi driver draws with the
  GPU, which the kernel's driver (built in: `nix/boot/linux/aarch64.config`)
  runs.  The Mesa of arm64 is Aurora's (`aurora-silicon/mesa`), whose
  asahi driver has the GPUs of the M3 and later Macs as well as the M1's
  and M2's, where upstream's has only those two.  It is the commit
  Aurora's own distributions ship with the kernel bunix has, since the
  two must speak the same GPU interface; it moves when the kernel does.
  x86-64's Mesa is upstream's.
- **LLVM inside Mesa** (`nix/desktop/mesa.sh`): the extension carries the
  part of LLVM that Mesa uses, and not LLVM's whole library.  radeonsi
  compiles with ACO, Mesa's own compiler for AMD's GPUs, since LLVM is
  built without AMD's target (`files/mesa/`).
- **niri draws with llvmpipe when told to**, which upstream's never
  does: `BUNIX_NIRI_SOFTWARE_RENDERING=1` (`files/niri/`, two patches:
  the switch, and the render node such a renderer needs).  The test
  machines have no GPU that draws, and only the test sets it; a machine
  without a GPU Mesa drives gets no desktop, as upstream has it.
- **libinput without its Python tools** (`libinput measure`, `analyze`,
  `replay`): the system has no Python.
- **Qt without its build tools** (moc, qmlcachegen, qmake, the QML
  tools, and the files a build of Qt software reads): 35 MB unpacked,
  12 MB of the extension's file, which is 265 MB on arm64.
- **Set-user-id in an extension**: sysext mounts an extension without
  `nosuid`, so `fusermount3` can be set-user-id root from it, as
  `passwd` is from `/usr`.  `images/extension.nix` takes the list
  (`set_user_id`), and `extension-parts.sh` writes the mode into the
  file system's tar file.
- **Not turned on from tty1**: the login screen takes tty1 as it starts,
  and with it the shell there, so `bunix ext enable desktop` typed on tty1
  stops before it changes anything, and points to tty2 or SSH.
- **C.UTF-8 in the base system** (`nix/base.nix`, `c-utf8-locale`): the
  locale systemd gives every service and session, and logins over SSH
  too; without it programs fall back to ASCII (Qt warns of it).

Status of the goal below: plan (2026-11-04); "Phases" says what is
there of it.

## The goal

bunix boots to graphics with the Buna logo, runs on touch screens, and is
used graphically from the first screen of the live stick to the end of
the install:

- the logo while the machine boots (live stick and installed system);
- no wired network: a simple screen to join a Wi-Fi network;
- a graphical installer: disk, time zone, host name, root password, a
  normal user;
- niri as the compositor, with DMS (Dux Modular Shell) as the desktop
  shell and its login screen (since 0.3.0);
- a normal user next to root, who runs admin tasks through run0 + polkit;
- one command, `buna`, for the system's own jobs:

```
buna install                    install from the live stick (refused on an installed system)
buna update                     update the system, with clear progress
buna doctor                     check the system's health
buna ext list                   the extensions (devtools, llvm, gcc, desktop) and their state
buna ext enable|disable <name>
```

## What is there today

- Kernel: on x86-64, what every machine needs to boot built in, and the
  drivers of GPUs, Wi-Fi, Bluetooth, sound and touch as signed modules,
  with the firmware they load; on arm64, a Mac's drivers built in, and
  no modules (docs/nix-usr-system.md, "What the image that boots lacks").
- iwd for Wi-Fi, networkd and resolved for IP.
- logind, polkit and run0; a person's account in wheel, with bash or
  fish; time zones.
- `bunix-install`, a text installer, which asks *desktop or console*
  (docs/install.md).
- The desktop extension, above.

## Decisions

| Question | Choice |
| --- | --- |
| Boot picture | the Buna logo, drawn by systemd's stub and again by `boot-picture`; no splash program |
| Kernel drivers | loadable modules (kmod), signed |
| Admin access | run0 + polkit |
| Compositor and shell | niri with DMS, a Quickshell (Qt/QML) shell; its login screen is dms-greeter, under greetd (`nix/desktop.nix`) |
| Graphics on the system | the `desktop` system extension, chosen at install: *Desktop or console?* (docs/schematics.md) |
| `buna` and its screens | Rust + GTK4/libadwaita (gtk4-rs) |
| Languages | Arabic and English from day 0: right-to-left layouts, Arabic fonts and keyboard |
| Logo | `files/branding/buna-logo.svg` |

Arabic is a requirement from the first release, which decided the
toolkit: GTK4 mirrors whole layouts for right-to-left languages and has
input methods and screen-reader support; Slint, lighter and made for touch,
only shapes right-to-left text.  GTK4 costs about 30 more libraries (glib,
pango, harfbuzz, fribidi, gdk-pixbuf, graphene, libadwaita, ...).  Every
screen, `buna` included, is translated with gettext.

### Units in an extension

The desktop extension brings systemd units of its own (the font cache,
accountsservice, greetd; later ALSA's volumes).  Two things make them
start:

- **systemd has to know them.**  It reads its units before
  `systemd-sysext.service` merges the extensions in early boot.  Every
  extension's `extension-release` file sets `EXTENSION_RELOAD_MANAGER=1`
  (`nix/images/extension-parts.sh`), so sysext reloads systemd right
  after the merge.
- **Something has to start them.**  The boot's jobs are planned before the
  merge, so a `.wants` link of `multi-user.target` would never be acted
  on.  Each unit is instead named by an `Upholds=` drop-in
  (`multi-user.target.d/<unit>.conf`): systemd starts an upheld unit
  whenever it is not running, including when it first appears.  An upheld
  unit must not fail at boot (prefix its command with `-`), or systemd
  keeps restarting it.  A service for a device only is asked for by the
  extension's udev rule instead (`SYSTEMD_WANTS`), when the device shows:
  speakersafetyd, for a Mac's speakers (docs/mac-speakers.md), and
  tiny-dfr, for a MacBook Pro's Touch Bar (docs/mac-touch-bar.md).

A service the system bus starts, when a program asks for its name, needs
neither: its D-Bus service file names it (`SystemdService=`), and the
bus reads the extension's service files after the merge (Flatpak's
system helper, docs/flatpak.md).

An extension's build refuses a service that nothing starts: no target
upholds it, it has no socket of its own, no udev rule of the
extension's asks for it, and no D-Bus service file names it
(`extension-parts.sh`; a socket, as devtools'
Nix daemon has, is started by `sockets.target`, which the same drop-in
asks again).  `tools/desktop-test.sh` checks that
the desktop's units run.

udev's rules and the system bus's policies are the same: each is read
before the merge.  After it, `systemd-sysext.service.d/bunix.conf` has
udev read its rules again and go over the input, sound, display and
backlight devices once more, for libinput's rules, speakersafetyd's and
tiny-dfr's (docs/mac-touch-bar.md); and has the bus read its policies again, without which
accountsservice cannot take its name on the bus.

### The keyring

A program keeps its secrets -- a browser's key for its saved passwords, a
command-line tool's login token -- in the person's keyring, through the
Secret Service (`org.freedesktop.secrets` on their session bus).  The
desktop's keyring is oo7-daemon (`nix/desktop.nix`, oo7), a user service
that starts with each person's services.  Its files are in
`~/.local/share/keyrings/v1/`, encrypted with a key made from its
password; gnome-keyring's, from another system, are taken over.

- **Unlocked by the login.**  greetd's PAM file has `pam_oo7`
  (`nix/desktop/greetd.sh`): it keeps the password a person logs in
  with, and hands it to their oo7-daemon once their session is open.
  The first login makes the keyring with that password.  It is optional
  in the PAM file: a keyring that does not open does not stop a login.
- **A password changed with `passwd` is not the keyring's.**  Only
  greetd's PAM file has `pam_oo7`; `passwd` is the base system's, which
  knows nothing of the extension.  Until the keyring's password is
  changed too, each login hands it the new one, which does not open it,
  and the keyring stays locked.  `oo7-cli change-secret` alone asks
  through a prompt niri does not have; change the keyring's file
  instead, with oo7-daemon started again with no password, so that the
  keyring it holds is locked and it writes nothing (oo7-cli asks the
  running daemon for a session, even for a file, and there is no D-Bus
  activation to start it):

  ```
  systemctl --user restart oo7-daemon
  oo7-cli change-secret --keyring ~/.local/share/keyrings/v1/login.keyring
  ```

  It asks for the old password, then the new one; a wrong old password
  changes nothing.  The next login unlocks the keyring.
- **Nothing asks for the password later.**  oo7 asks through GNOME
  Shell's or Plasma's prompt, and niri with DMS has neither: a keyring
  that is locked stays locked until the next login.
- **A sandboxed application's way to it is the portal.**  Flatpak
  keeps the Secret Service from an application, which asks the desktop
  portal for one secret of its own instead.  oo7's backend for it
  (oo7-portal, started by the session bus when the portal asks) keeps
  that secret in the keyring, as "Secret Portal token for" the
  application (docs/flatpak.md).
- **Not on a console.**  A console has no session bus (the base builds
  dbus without the user session, `nix/base/dbus.sh`), and so no
  keyring: its programs keep their secrets in files, which the encrypted
  root protects.  oo7 is in the desktop extension only.

#### On a PC with a TPM

On x86_64, a machine with a TPM 2.0 opens a person's keyring with a key
the TPM keeps, and not with their login password.  At their first login
there, greetd's PAM file runs `/usr/lib/bunix/keyring-tpm-key`
(`files/oo7`), which makes a random key of 128 bits and seals it with
`systemd-creds` to three things: the TPM, this install's host key
(`/var/lib/systemd/credential.secret`), and PCR 7, which holds Secure
Boot's state.  The sealed key is
`~/.config/credstore.encrypted/oo7.keyring-encryption-password`, which
oo7-daemon is given when it starts (`ImportCredential=`); it makes the
keyring with it.  The key is made before the person's services start,
so that oo7-daemon has it from its first start; `pam_oo7` is skipped
for that person from then on, in the session and in a password change
at the login screen.

- **`passwd` changes nothing.**  The login password is not the
  keyring's.
- **A change to what PCR 7 holds needs the recovery key.**  A kernel
  update leaves PCR 7 as it is.  Enrolling a key, turning Secure Boot
  off or on, a firmware update that changes Secure Boot's lists, a
  cleared TPM, and (to be checked against shim) an update of shim or of
  its SBAT level change it.  Then the TPM does not unseal the key:
  oo7-daemon starts without it, and the keyring stays locked.
  `bunix-keyring recovery-key` shows the key while the TPM still opens
  it: write it down.  `bunix-keyring recover` asks for it, seals it
  again, and keeps it only if oo7-daemon, started again with it, opens
  the keyring, which it does only if the key opens every item.  It works
  as well when the sealed key was lost.  Sealing is root's (`run0`, so
  it needs someone who may use it), because systemd-creds, run by a
  user, seals with PCRs of its own choosing.
- **A keyring made with the login password stays so**: one made before
  the machine had a TPM key for it, or gnome-keyring's or KWallet's,
  which oo7 takes over.  Only a person with no keyring at all gets a TPM
  key.
- **A PC without a TPM 2.0** opens the keyring with the login password,
  as a Mac does.

#### What it protects against

- **On a PC with a TPM**, a copy of the disk is of no use against the
  keyring: its key is sealed by this machine's TPM, and 128 random bits
  cannot be guessed as a password can.  Root on the running machine is
  not kept out: root can ask the TPM to unseal the key, as systemd does
  for the person.
- **On a Mac, and on a PC without a TPM**, the keyring's key is made
  from the login password, and a copy of the disk can be attacked by
  guessing it.  Apple Silicon has no TPM, and sealing with the Secure
  Enclave needs a key bag that Aurora's SEP driver can make on an M1
  only by rewriting records macOS owns in the enclave's store, which
  bunix does not do
  ([#51](https://github.com/bunasys/bunix/issues/51)).

The encrypted root (phase 6, below) is to protect the disk as a whole.

## Phases

Each phase ends with a QEMU test, and with a release when it changes the
installed system.

1. **The boot picture** (done).  No splash program: the kernel image
   carries the logo (`--splash`, files/branding/splash.bmp), systemd's
   stub draws it before the kernel starts, and the kernel's console
   writes nothing over it until there is text to write.  `boot-picture`
   draws it again when a GPU's driver takes the screen
   (docs/nix-usr-system.md, "What the image that boots lacks").
   `tools/render-branding.sh` renders it from the SVG.  The boot menu is
   hidden and lists only bunix (`timeout 0`, `auto-entries no`).

2. **Modules and firmware** (done, x86-64).  The drivers of what only
   some machines have (GPUs: i915, xe, amdgpu, radeon; Wi-Fi, Bluetooth,
   sound, touch) and every driver that loads firmware are modules,
   signed with a key each kernel build makes and throws away
   (`MODULE_SIG_FORCE`: no other module loads).  Of linux-firmware, what
   GPUs, Wi-Fi, Bluetooth and wired network chips take, compressed, in
   /usr.  Every machine gets the same signed /usr, so an installed system
   has all the modules; only the ones for its own hardware load.  arm64
   has no modules: a Mac's drivers are built in.

3. **Graphics stack** (done): the `desktop` extension (above), not the
   base: a console install leaves it out, a desktop install merges it
   (docs/schematics.md, "Desktop or console").  The kernel's GPU drivers,
   their firmware and hwdb stay in the base, which consoles need too.

4. **Users** (done): polkit, run0, logind sessions, time zones; the
   installer makes a person's account (docs/install.md).  Still to do:
   the live stick runs its screens as an unprivileged user.

5. **`buna`.**  A Rust program.  `update` and `ext` talk to sysupdated over
   D-Bus (systemd's `org.freedesktop.sysupdate1`, which reports progress);
   `doctor` collects what the boot checks look at today (failed units,
   Secure Boot and MOK state, /usr verity, free space, boot counting,
   network); `install` takes over `bunix-install`'s logic, which stays as
   the text-mode fallback until `buna install` passes the same tests.

6. **The graphical first run.**  The live stick carries the `desktop`
   extension, for bunix-install to copy.  Planned: the live system
   merges it from the stick, and starts
   niri with one app, full screen: welcome, network (Wi-Fi through iwd's
   D-Bus API when no cable is plugged in), then the installer (desktop or
   console, disk, encryption, time zone, host name, root password, user),
   progress, restart.  A desktop install copies the extension from the
   stick, so it needs no network.  Touch: an on-screen keyboard and
   gestures.  Arabic and English, chosen on the first screen; the Arabic
   keyboard layout available everywhere.

   **Encryption** (one more choice, on by default for desktops): the root
   partition -- /etc, /var and /home, everything that is the user's -- is
   LUKS2.  /usr is not encrypted: it is the same public image on every
   machine, and dm-verity under the signed UKI already guards it against
   changes (docs/updates.md).  The boot partition holds only signed UKIs;
   swap is zram, in memory.
   - bunix-install formats the root encrypted, where it creates it
     today; and systemd-repart, which makes the root of a disk image at
     first boot, the same (`Encrypt=` in `repart.d/50-root.conf`).
   - Unlocked by the TPM, bound to Secure Boot (PCR 7) and to bunix's
     signed PCR policy, so an update needs no new enrolment; with a PIN by
     default (`systemd-cryptenroll --tpm2-with-pin`), so a stolen machine
     does not unlock itself.  Machines without a TPM 2.0 use a passphrase.
   - A recovery key, shown once in the installer (as text and a QR code),
     for a cleared TPM or a new main board.
   - The initrd asks for the PIN or passphrase, in Arabic or English.

7. **The installed desktop.**  A login screen, a niri session with DMS
   for the user (0.3.0), `buna update` as a graphical notification.

## Open points

- The screen blinks off for 1-3 s when the Intel driver takes over from the
  firmware's picture, on the Coffee Lake test machine's eDP panel (and
  likely other Gen9 panels).  The firmware drives the panel's clock with
  spread spectrum (DPLL0 `ctrl1` 0x13, a 0.25% slower link: M/N data
  6937900, link 289079 over 2^23 and 2^19), the driver without (0x3; M/N
  6920601, 288358), so its seamless takeover ("fastset") check fails and
  it does a full modeset.  `i915.panel_use_ssc` does not change Gen9 DP
  clocks, and no integer link clock reproduces the firmware's M/N exactly:
  a fix has to inherit spread spectrum and the firmware's M/N, which
  belongs upstream.  Found with a signed UKI add-on carrying
  `drm.debug=0x1e` (`ukify build --stub=.../addonx64.efi.stub`, installed
  in `$BOOT/EFI/Linux/<uki>.efi.extra.d/`).

- A Mac's GPU drawing the desktop has not been tried: the tests' machines
  are virtual, and draw with llvmpipe.  The MacBook Pro M1 is the first
  to try it on, then an M3 or later Mac, which is what Aurora's Mesa is
  for.
- Headers for building against the desktop libraries belong
  with `gcc` or in a `desktop-devel` extension: not decided.
- An on-screen keyboard that handles Arabic.
- A Mac's speakers: macaudio leaves them off until a speaker safety
  daemon (speakersafetyd, or Aurora's speakerguardd) runs, and Asahi's
  processing for them (asahi-audio) is not there yet.  Under way:
  docs/mac-speakers.md.
- The cards' volumes are restored once, as the extension is merged
  (`alsa-restore.service`): a card that appears later, a USB headset,
  starts at its driver's levels, until PipeWire sets its own.  A restore
  per card, from a udev rule, would cover it.
