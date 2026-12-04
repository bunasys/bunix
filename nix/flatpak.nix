# Flatpak, with Flathub as its remote, and the desktop portal that
# sandboxed applications reach the desktop through (docs/flatpak.md);
# and what they need that the system has not.  They go into the desktop
# extension (images/desktop.nix), and what they need with them.
#
#   nix-build /bunix/nix/flatpak.nix -A flatpak
{ system ? builtins.currentSystem }:

let
  toolchain = import ./toolchain.nix { inherit system; };
  tools = import ./tools.nix { inherit system; };
  base = import ./base.nix { inherit system; };
  desktop = import ./desktop.nix { inherit system; };
  sources = builtins.fromJSON (builtins.readFile ./sources.json);
  inherit (toolchain) glibc;
  inherit (base) meson ninja pkgconf;

  mkSystemPackage = import ./system-package.nix {
    inherit system;
    inherit (tools) buildEnvironment;
    defaultEnv = tools.compilerFlags;
  };

  # ---- GnuPG: what checks Flathub's signatures ---------------------------------------

  # OSTree checks the signature of every commit it pulls from a remote,
  # and Flathub signs with OpenPGP: through GPGME, which runs gpg.  The
  # system checks its own updates with sqv, which GPGME cannot use.
  # GnuPG's tarballs are bzip2's.

  # tools.bash: gpgrt-config, which the libraries' builds below find it
  # with, is a shell script
  libgpg-error = mkSystemPackage {
    name = "libgpg-error";
    source = sources.libgpg-error;
    script = ./autotools.sh;
    depends = [ glibc tools.bash ];
    buildDepends = [ base.bzip2 ];
    env = { configure_arguments = "--disable-static --disable-doc --disable-nls"; };
  };

  libassuan = mkSystemPackage {
    name = "libassuan";
    source = sources.libassuan;
    script = ./autotools.sh;
    depends = [ glibc libgpg-error ];
    buildDepends = [ base.bzip2 ];
    env = { configure_arguments = "--disable-static --disable-doc"; };
  };

  libgcrypt = mkSystemPackage {
    name = "libgcrypt";
    source = sources.libgcrypt;
    script = ./autotools.sh;
    depends = [ glibc libgpg-error ];
    buildDepends = [ base.bzip2 ];
    env = { configure_arguments = "--disable-static --disable-doc"; };
  };

  libksba = mkSystemPackage {
    name = "libksba";
    source = sources.libksba;
    script = ./autotools.sh;
    depends = [ glibc libgpg-error ];
    buildDepends = [ base.bzip2 ];
    env = { configure_arguments = "--disable-static"; };
  };

  npth = mkSystemPackage {
    name = "npth";
    source = sources.npth;
    script = ./autotools.sh;
    depends = [ glibc ];
    buildDepends = [ base.bzip2 ];
    env = { configure_arguments = "--disable-static"; };
  };

  # gpg and gpg-agent, and gpgconf, which GPGME finds them with.  Not
  # what is for a person's own keys and mail: smart cards, S/MIME
  # (gpgsm), the key servers' dirmngr, keyboxd and its SQLite, TPMs,
  # LDAP, Web Key Directory.  A person who wants those has another GnuPG.
  #
  # In /usr/lib/gnupg, not /usr/bin: the system's /usr/bin/gpg is bunix's
  # own, which checks an update's signature with sqv and does nothing
  # else (files/rootfs/usr/bin/gpg), and an extension's file at a path
  # the system has is dropped (images/extension-parts.sh).  gpgconf says
  # where gpg is from where it was built to be, so GPGME finds this gpg.
  gnupg = mkSystemPackage {
    name = "gnupg";
    source = sources.gnupg;
    script = ./autotools.sh;
    depends = [ glibc libgpg-error libgcrypt libassuan libksba npth base.zlib base.bzip2 ];
    env = { configure_arguments = "--bindir=/usr/lib/gnupg --libexecdir=/usr/lib/gnupg --disable-gpgsm --disable-scdaemon --disable-dirmngr --disable-keyboxd --disable-tpm2d --disable-doc --disable-gpgtar --disable-wks-tools --disable-card-support --disable-ccid-driver --disable-sqlite --disable-tofu --disable-ldap --disable-gnutls --disable-ntbtls --disable-libdns --disable-photo-viewers --disable-nls"; };
  };

  # GPGME: the library OSTree asks to check a signature, which runs gpg
  # for it.  The C library only: 2.x has no other.  It looks for gpgconf
  # in GnuPG's directory alone (--enable-fixed-path), and not on PATH,
  # where it would find no gpgconf and then the system's gpg.
  gpgme = mkSystemPackage {
    name = "gpgme";
    source = sources.gpgme;
    script = ./autotools.sh;
    depends = [ glibc libgpg-error libassuan gnupg ];
    buildDepends = [ base.bzip2 ];
    env = { configure_arguments = "--enable-fixed-path=/usr/lib/gnupg --disable-static --disable-gpg-test --disable-gpgsm-test --disable-gpgconf-test --disable-g13-test"; };
  };

  # ---- What Flatpak is written with ------------------------------------------------

  # JSON for GLib: OCI images' manifests, and the portal's.
  json-glib = mkSystemPackage {
    name = "json-glib";
    source = sources.json-glib;
    script = ./meson.sh;
    depends = [ glibc base.glib ];
    buildDepends = [ meson ninja pkgconf ];
    env = { meson_arguments = "-Dintrospection=disabled -Ddocumentation=disabled -Dman=false -Dtests=false -Dconformance=false -Dnls=disabled -Dinstalled_tests=false"; };
  };

  # libseccomp: the system calls an application's sandbox refuses.  gperf
  # makes its table of their names.
  libseccomp = mkSystemPackage {
    name = "libseccomp";
    source = sources.libseccomp;
    script = ./autotools.sh;
    depends = [ glibc ];
    buildDepends = [ base.gperf ];
    env = { configure_arguments = "--disable-static"; };
  };

  # libfyaml and libxmlb: YAML and a compiled XML store, AppStream's.
  libfyaml = mkSystemPackage {
    name = "libfyaml";
    source = sources.libfyaml;
    script = ./autotools.sh;
    depends = [ glibc ];
    env = { configure_arguments = "--disable-static"; };
  };

  libxmlb = mkSystemPackage {
    name = "libxmlb";
    source = sources.libxmlb;
    script = ./meson.sh;
    depends = [ glibc base.glib tools.xz base.zstd ];
    buildDepends = [ meson ninja pkgconf tools.python ];
    env = { meson_arguments = "-Dgtkdoc=false -Dintrospection=false -Dtests=false -Dstemmer=false -Dcli=false -Dlzma=enabled -Dzstd=enabled"; };
  };

  # AppStream: applications' descriptions, which Flatpak reads from a
  # remote's metadata (`flatpak search`).  The library only: no
  # appstreamcli, no stemming, no Qt.  gperf and msgfmt are its build's.
  appstream = mkSystemPackage {
    name = "appstream";
    source = sources.appstream;
    script = ./meson.sh;
    depends = [ glibc base.glib base.curl desktop.libxml2 libfyaml libxmlb base.zstd base.systemd ];
    buildDepends = [ meson ninja pkgconf base.gperf base.gettext tools.python ];
    env = { meson_arguments = "-Dstemming=false -Dsystemd=true -Dvapi=false -Dqt=false -Dcompose=false -Dbash-completion=false -Dapt-support=false -Dgir=false -Dtools=false -Dzstd-support=true -Dblake3-support=false -Ddisplay-detection=none -Ddocs=false -Dapidocs=false -Dinstall-docs=false -Dman=false"; };
  };

  # OSTree: the repository Flatpak keeps applications and runtimes in
  # (/var/lib/flatpak/repo), and pulls them into over HTTPS with curl
  # (flatpak/ostree.sh).
  ostree = mkSystemPackage {
    name = "ostree";
    source = sources.ostree;
    script = ./flatpak/ostree.sh;
    depends = [ glibc base.glib tools.xz base.zlib base.e2fsprogs base.curl gpgme libgpg-error base.libarchive base.openssl base.util-linux base.systemd ];
    buildDepends = [ pkgconf ];
  };

  # bubblewrap: the sandbox an application runs in, made of the user
  # namespaces the kernel gives anyone (not set-user-id).
  bubblewrap = mkSystemPackage {
    name = "bubblewrap";
    source = sources.bubblewrap;
    script = ./meson.sh;
    depends = [ glibc base.libcap ];
    buildDepends = [ meson ninja pkgconf tools.python ];
    env = { meson_arguments = "-Dman=disabled -Dtests=false -Dselinux=disabled -Dbash_completion=disabled -Dzsh_completion=disabled"; };
  };

  # xdg-dbus-proxy: what of the session and system buses an application
  # may see, filtered.
  xdg-dbus-proxy = mkSystemPackage {
    name = "xdg-dbus-proxy";
    source = sources.xdg-dbus-proxy;
    script = ./meson.sh;
    depends = [ glibc base.glib ];
    buildDepends = [ meson ninja pkgconf ];
    env = { meson_arguments = "-Dman=disabled -Dtests=false -Dinstalled_tests=false"; };
  };

  # pyparsing: Flatpak's build generates its GVariant code with it.
  python-pyparsing = mkSystemPackage {
    name = "python-pyparsing";
    source = sources.python-pyparsing;
    script = ./base/python-module.sh;
    depends = [ tools.python ];
    env = { module_paths = "pyparsing"; };
  };

  # ---- Flatpak -------------------------------------------------------------------

  # Flatpak, its system helper (installs for the whole machine, asked of
  # polkit), and Flathub, which the system installation is given the
  # first time it is used (flatpak/flatpak.sh).
  flatpak = mkSystemPackage {
    name = "flatpak";
    source = sources.flatpak;
    script = ./flatpak/flatpak.sh;
    depends = [
      glibc base.glib base.libarchive base.curl desktop.libxml2 base.zstd base.systemd base.polkit
      base.libcap desktop.libfuse3 ostree json-glib appstream desktop.gdk-pixbuf libseccomp gpgme
      desktop.wayland bubblewrap xdg-dbus-proxy tools.bash
    ];
    buildDepends = [ meson ninja pkgconf tools.bison tools.python python-pyparsing desktop.wayland-protocols base.gettext ];
    env = { flathub = ./flatpak/flathub.flatpakrepo; };
  };

  # ---- The desktop portal ------------------------------------------------------------

  # GStreamer's core, and of its base plugins the libraries alone
  # (-Dauto_features=disabled: no plugin): the portal's build asks for
  # pbutils, with which it checks a notification's sound.  flex and bison
  # are GStreamer's parser's.
  gstreamer = mkSystemPackage {
    name = "gstreamer";
    source = sources.gstreamer;
    script = ./meson.sh;
    depends = [ glibc base.glib ];
    buildDepends = [ meson ninja pkgconf base.flex tools.bison tools.python ];
    env = { meson_arguments = "-Dauto_features=disabled -Dexamples=disabled -Dtests=disabled -Dbenchmarks=disabled -Dtools=disabled -Ddoc=disabled -Dintrospection=disabled -Dnls=disabled"; };
  };

  gst-plugins-base = mkSystemPackage {
    name = "gst-plugins-base";
    source = sources.gst-plugins-base;
    script = ./meson.sh;
    depends = [ glibc base.glib gstreamer ];
    buildDepends = [ meson ninja pkgconf tools.python ];
    env = { meson_arguments = "-Dauto_features=disabled -Dexamples=disabled -Dtests=disabled -Dtools=disabled -Ddoc=disabled -Dintrospection=disabled -Dnls=disabled"; };
  };

  # xdg-desktop-portal: the D-Bus service a sandboxed application asks to
  # open a link or a file outside its sandbox, and the document portal
  # that hands it files (FUSE).  No backend: niri has none of its own,
  # and GTK's would bring GTK 3; what needs one (a file chooser) is left
  # to the application's own.  Pictures an application hands it are
  # checked in a bubblewrap sandbox; sounds are not checked, which would
  # take GStreamer's WAV plugin.
  xdg-desktop-portal = mkSystemPackage {
    name = "xdg-desktop-portal";
    source = sources.xdg-desktop-portal;
    script = ./meson.sh;
    depends = [ glibc base.glib json-glib desktop.libfuse3 desktop.gdk-pixbuf gstreamer gst-plugins-base desktop.pipewire base.systemd flatpak bubblewrap ];
    buildDepends = [ meson ninja pkgconf tools.python base.gettext ];
    env = { meson_arguments = "-Dflatpak-interfaces=enabled -Dgeoclue=disabled -Dgudev=disabled -Dsystemd=enabled -Ddocumentation=disabled -Dtests=disabled -Dinstalled-tests=false -Dman-pages=disabled -Dsandboxed-image-validation=enabled -Dsandboxed-sound-validation=disabled"; };
  };

in
{
  inherit libgpg-error libassuan libgcrypt libksba npth gnupg gpgme;
  inherit json-glib libseccomp libfyaml libxmlb appstream ostree bubblewrap xdg-dbus-proxy python-pyparsing;
  inherit flatpak gstreamer gst-plugins-base xdg-desktop-portal;
}
