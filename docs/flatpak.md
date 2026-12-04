# Flatpak

The desktop extension has Flatpak, with Flathub as its remote, and
xdg-desktop-portal, through which a sandboxed application opens a link
or a file outside its sandbox.  Applications come from Flathub; bunix
builds none of them.

```
flatpak install flathub org.mozilla.firefox
flatpak run org.mozilla.firefox
```

An install for the whole machine (the system installation,
`/var/lib/flatpak`) asks polkit, which asks a member of wheel for their
own password, as run0 does.  `flatpak install --user` installs for one
person, in their home, and asks nobody.

Status (2026-12-03): written, not yet built.  `nix/flatpak.nix` has the
packages; `tools/desktop-test.sh`, step 5, has what is tested.

## What is in it

`nix/flatpak.nix`, each package built as the system's are:

- **Flatpak** 1.18 and its system helper (`flatpak/flatpak.sh`).
- **OSTree**: the repository Flatpak keeps applications in, pulled over
  HTTPS with curl (`flatpak/ostree.sh`).  Not what makes it a system's
  update method: its boot units and initramfs pieces are left out.
- **bubblewrap**, the sandbox, and **xdg-dbus-proxy**, which filters the
  buses for it.  bubblewrap is not set-user-id: it makes the sandbox
  from the user namespaces the kernel gives anyone (`CONFIG_USER_NS`).
- **Sequoia's gpg and GPGME**: OSTree checks the OpenPGP signature of
  every commit it pulls from Flathub, through GPGME, which runs a gpg.
  That gpg is Sequoia's (sequoia-chameleon-gnupg, with Botan, as sqv
  is), with SQLite for the certificates it keeps; there is no GnuPG.  In
  `/usr/lib/sequoia-gpg`, where GPGME alone looks for it: `/usr/bin/gpg`
  is the system's, which only checks an update's signature with sqv.
- **AppStream**, with libxmlb and libfyaml: applications' descriptions,
  for `flatpak search`.  **json-glib**, **libseccomp**, and
  **pyparsing** for Flatpak's build.
- **xdg-desktop-portal** 1.22, without a backend; and **GStreamer**'s
  core and base libraries without plugins, since the portal's build asks
  for pbutils.

## Decisions

| Question | Choice | Why |
| --- | --- | --- |
| Where it ships | the desktop extension | A sandboxed application needs a desktop; a console has no use for one. |
| Flathub | `/usr/share/flatpak/remotes.d/flathub.flatpakrepo` | Flatpak adds a remote it finds there to the system installation the first time it opens it, once: one a person removes stays removed.  An extension cannot bring `/etc/flatpak/remotes.d`, which is the machine's own. |
| A person's own installation | not given Flathub | Flatpak applies remotes.d to the system installation only.  `flatpak remote-add --user flathub https://dl.flathub.org/repo/flathub.flatpakrepo` adds it there. |
| Portal backend | none, for now (#53) | niri has none of its own; GTK's would bring GTK 3, GNOME's GTK 4, libadwaita and Nautilus.  Without one, the portal hands files over (the document portal), keeps permissions, and answers what needs no backend: NetworkMonitor, MemoryMonitor, PowerProfileMonitor, ProxyResolver, Trash, Realtime, GameMode.  It has no OpenURI, which 1.22 offers only with a backend's app chooser: **a link or file an application opens does not reach the person's browser or other applications.**  Nor Settings (dark mode), notifications, screenshots or screen sharing.  An application that asks for a file chooser falls back to its own dialog. |
| Notification sounds | not checked | Checking one takes GStreamer's WAV plugin, which is in gst-plugins-good; the portal is built with `-Dsandboxed-sound-validation=disabled`.  Pictures are checked, in a bubblewrap sandbox. |
| Signatures | Sequoia's gpg, in `/usr/lib/sequoia-gpg`; no GnuPG | OSTree speaks only GPGME, and GPGME runs a gpg; sqv, which the system checks its updates with, is not one.  Sequoia's gpg is gpg's command line on the same OpenPGP library as sqv.  GPGME and its libgpg-error and libassuan stay: they are GnuPG's project's, but none of GnuPG's programs.  Out of `/usr/bin`, so the system's `gpg` stays the one updates are checked with, whether the extension is merged or not. |

## How it starts

- **The system helper** is started by the system bus when Flatpak asks
  for its name: its D-Bus service file names its unit
  (`SystemdService=`).  The extension's build counts that as what starts
  a service (`nix/images/extension-parts.sh`), and the bus reads an
  extension's service files again after a merge
  (`systemd-sysext.service.d/bunix.conf`).  Its user, `flatpak`, is
  made before it starts, as greetd's is, since the boot's sysusers may
  run before the merge.
- **The portal** and Flatpak's session helper are user services, started
  by a person's session bus.
- **Applications' menu entries**: Flatpak's environment generators add
  its exports to `XDG_DATA_DIRS` in a person's systemd session, where
  DMS's launcher looks.  Its `/etc/profile.d` script, which does the
  same for a login shell, is not in the extension.

## Not tested yet

- `tools/desktop-test.sh` runs with no network, so nothing is installed
  from Flathub there.  On a machine: install an application (the first
  pull is the first time OSTree checks a signature with Sequoia's gpg
  through GPGME), run it, and check that its menu entry shows in DMS's
  launcher after a new login.  (Opening a link from it waits for a
  portal backend, #53.)
- Whether DMS's launcher sees the generators' `XDG_DATA_DIRS`: niri's
  session imports systemd's user environment, which should carry it.
