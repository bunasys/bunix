# Flatpak

The desktop extension has Flatpak, with Flathub as its remote, and
xdg-desktop-portal with GTK's backend, through which a sandboxed
application opens a link or a file outside its sandbox.  Applications
come from Flathub; bunix builds none of them.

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
  That gpg is Sequoia's (sequoia-chameleon-gnupg, with OpenSSL, as
  sqv is), with SQLite for the certificates it keeps; there is no GnuPG.  In
  `/usr/lib/sequoia-gpg`, where GPGME alone looks for it: `/usr/bin/gpg`
  is the system's, which only checks an update's signature with sqv.
  Sequoia's gpg reads `pubring.gpg` but keeps what it imports in
  `pubring.cert.d`, and OSTree copied the first as a remote's keyring:
  an empty one.  OSTree is patched to write what gpg exports
  (`files/ostree/`).
- **AppStream**, with libxmlb and libfyaml: applications' descriptions,
  for `flatpak search`.  **json-glib**, **libseccomp**, and
  **pyparsing** for Flatpak's build.
- **xdg-desktop-portal** 1.22; and **GStreamer**'s core and base
  libraries without plugins, since the portal's build asks for pbutils.
- **xdg-desktop-portal-gtk** 1.15, the portal's backend, on **GTK 3**
  (Wayland only, printing to a file only), with **libepoxy** and
  **ATK** (at-spi2-core's, ATK alone).  The rest of what GTK 3 needs
  (cairo, pango, HarfBuzz, FriBidi, gdk-pixbuf, xkbcommon, Wayland) the
  extension had already.  Built without three of the backend's parts,
  each of which reads GNOME's GSettings schemas
  (gsettings-desktop-schemas), which bunix does not have:
  Wallpaper (which needs gnome-desktop as well), Settings and Lockdown
  (`flatpak/xdg-desktop-portal-gtk.sh`).

## Decisions

| Question | Choice | Why |
| --- | --- | --- |
| Where it ships | the desktop extension | A sandboxed application needs a desktop; a console has no use for one. |
| Flathub | `/usr/share/flatpak/remotes.d/flathub.flatpakrepo` | Flatpak adds a remote it finds there to the system installation the first time it opens it, once: one a person removes stays removed.  An extension cannot bring `/etc/flatpak/remotes.d`, which is the machine's own. |
| A person's own installation | not given Flathub | Flatpak applies remotes.d to the system installation only.  `flatpak remote-add --user flathub https://dl.flathub.org/repo/flathub.flatpakrepo` adds it there. |
| Portal backend | GTK's, xdg-desktop-portal-gtk (#53) | niri has none of its own.  GTK's brings three libraries the extension did not have: GTK 3, libepoxy and ATK.  GNOME's would bring GTK 4, libadwaita and Nautilus (its file chooser); KDE's, KDE Frameworks.  Without a backend the portal has no OpenURI, which 1.22 offers only with a backend's app chooser: a link or file an application opened did not reach the person's browser or other applications.  With GTK's: OpenURI (its app chooser, which a link to a web site skips for the default browser), FileChooser, Notification (handed to DMS's notifications), Print (to a file), Inhibit, Access, Account, Email and DynamicLauncher.  What needs no backend stays as it was: the document portal, NetworkMonitor, MemoryMonitor, PowerProfileMonitor, ProxyResolver, Trash, Realtime, GameMode. |
| Which backend for which interface | `default=gtk`, and oo7's for Secret, in `/usr/share/xdg-desktop-portal/portals.conf` | GTK's for every interface it has: one it does not have stays unanswered either way, and a list of interfaces would have to follow its own.  Secret is named, since oo7's backend offers itself to GNOME alone (`UseIn=gnome`) and the portal's last resort is GTK's only.  `portals.conf` and not `niri-portals.conf`, so that it holds when the portal starts before niri has given the session `XDG_CURRENT_DESKTOP`.  niri's own `niri-portals.conf` is not installed: it names GNOME's backend first and gnome-keyring, which bunix has neither of.  Without a configuration the portal would take GTK's anyway, as a last resort, with a warning for each interface.  A machine's `/etc/xdg-desktop-portal` and a person's `~/.config/xdg-desktop-portal` come before it, and an interface theirs gives no backend for is still looked up in it. |
| Secret | oo7's backend, oo7-portal (#51) | A sandboxed application cannot reach the Secret Service, which Flatpak keeps from it, and asks the portal for one secret of its own: Electron's and Chromium's Flatpaks encrypt what they keep with it, and some (Mailspring) do not go on without it.  oo7-portal makes the secret, keeps it in the person's keyring by the application's name, and hands the same one back each time (`desktop/oo7.sh`; docs/desktop.md, "The keyring").  Built with ashpd 0.14.3, not the 0.14.2 oo7 0.7.3 was released with, which refused a request with no token, as Chromium's are.  A locked keyring gives none: nothing on niri asks for its password. |
| Settings (dark mode, accent colour, fonts) | not answered | GTK's backend reads them from GNOME's GSettings (org.gnome.desktop.interface), and bunix has neither those schemas nor dconf, which keeps what is set in them: it would answer GNOME's defaults, whatever DMS shows.  Built without it (`-Dsettings=disabled`). |
| Screenshot, ScreenCast, Wallpaper, GlobalShortcuts | not answered | GTK's backend has none of them but Wallpaper, built without; niri's screencasting needs GNOME's backend. |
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
- **The portal**, its backends and Flatpak's session helper are user
  services, started by a person's session bus: a backend when the
  portal first asks for it.
- **Applications' menu entries**: Flatpak's environment generators add
  its exports to `XDG_DATA_DIRS` in a person's systemd session, where
  DMS's launcher looks.  Its `/etc/profile.d` script, which does the
  same for a login shell, is not in the extension.

## "public key not found"

Flathub added by bunix 0.5.6 or before has an empty keyring, and stays
so after an update: nothing imports its key again.  Update first (0.5.6
itself writes an empty one again), and then:

```
sed -n 's/^GPGKey=//p' /usr/share/flatpak/remotes.d/flathub.flatpakrepo | base64 -d |
    flatpak remote-modify --system --gpg-import=- flathub
```

Where Flathub was added with `--user` too, the same again with `--user`
for `--system`.

## Not tested yet

- `tools/desktop-test.sh` runs with no network, so nothing is installed
  from Flathub there.  On a machine: install an application (the first
  pull is the first time OSTree checks a signature with Sequoia's gpg
  through GPGME), run it, and check that its menu entry shows in DMS's
  launcher after a new login; open a link from it, which should show in
  the person's browser (the test opens one through the portal from
  outside a sandbox, to a browser of its own), and a file with its file
  chooser.
- Whether DMS's launcher sees the generators' `XDG_DATA_DIRS`: niri's
  session imports systemd's user environment, which should carry it.
