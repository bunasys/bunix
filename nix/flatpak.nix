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
  fetch = import ./fetch.nix;
  inherit (toolchain) glibc;
  inherit (base) meson ninja pkgconf;

  mkSystemPackage = import ./system-package.nix {
    inherit system;
    inherit (tools) buildEnvironment;
    defaultEnv = tools.compilerFlags;
  };

  # ---- OpenPGP: what checks Flathub's signatures ------------------------------------

  # OSTree checks the signature of every commit it pulls from a remote,
  # and Flathub signs with OpenPGP: through GPGME, which runs a gpg.  Not
  # GnuPG's: Sequoia's (sequoia-chameleon-gnupg), gpg's command line on
  # the OpenPGP library sqv checks the system's updates with.  The
  # system's own /usr/bin/gpg is bunix's, which checks an update's
  # signature with sqv and does nothing else (images/system/usr/bin/gpg).
  # GPGME and its two libraries are GnuPG's project's; their tarballs
  # are bzip2's.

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

  # SQLite: the store of certificates Sequoia's gpg keeps in its home
  # (rusqlite, which links it).  The library, and its shell.
  sqlite = mkSystemPackage {
    name = "sqlite";
    source = sources.sqlite;
    script = ./autotools.sh;
    depends = [ glibc base.zlib ];
    env = { configure_arguments = "--disable-static --disable-readline"; };
  };

  # Sequoia's gpg, in /usr/lib/sequoia-gpg as `gpg`, the one name GPGME
  # looks for there (flatpak/sequoia-chameleon-gnupg.sh); not on PATH.
  # With OpenSSL's cryptography, as sqv is (base.nix says why); llvm for
  # bindgen, which makes OpenSSL's Rust bindings.  CMake: aws-lc, the
  # cryptography of its HTTP client's TLS (for key servers), is built by
  # cargo with it.
  # gccLibraries: a Rust program asks for libgcc_s.
  sequoia-chameleon-gnupg = mkSystemPackage {
    name = "sequoia-chameleon-gnupg";
    source = sources.sequoia-chameleon-gnupg;
    script = ./flatpak/sequoia-chameleon-gnupg.sh;
    depends = [ glibc toolchain.gccLibraries sqlite base.openssl ];
    buildDepends = [ base.rust pkgconf base.llvm base.cmake ];
    env = {
      cargo_arguments = "--no-default-features --features crypto-openssl";
      # sequoia-ipc's build would compile an example's Cap'n Proto schema
      # with capnp, which bunix does not have; the library does not use it
      patches = [ ../files/sequoia-chameleon-gnupg/sequoia-ipc-no-example-capnp.patch ];
      # the crate's own Cargo.lock
      crates = map (crate: fetch {
        url = "https://static.crates.io/crates/${crate.name}/${crate.name}-${crate.version}.crate";
        inherit (crate) sha256;
      }) (builtins.fromJSON (builtins.readFile ./flatpak/sequoia-chameleon-gnupg-crates.json));
    };
  };

  # GPGME: the library OSTree asks to check a signature, which runs gpg
  # for it.  The C library only: 2.x has no other.  It looks in
  # /usr/lib/sequoia-gpg alone (--enable-fixed-path), not on PATH, where
  # it would find the system's gpg; with no gpgconf there, it runs that
  # gpg directly, as it would GnuPG 1's.
  gpgme = mkSystemPackage {
    name = "gpgme";
    source = sources.gpgme;
    script = ./autotools.sh;
    depends = [ glibc libgpg-error libassuan sequoia-chameleon-gnupg ];
    buildDepends = [ base.bzip2 ];
    env = { configure_arguments = "--enable-fixed-path=/usr/lib/sequoia-gpg --disable-static --disable-gpg-test --disable-gpgsm-test --disable-gpgconf-test --disable-g13-test"; };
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
    script = ./flatpak/appstream.sh;
    depends = [ glibc base.glib base.curl desktop.libxml2 libfyaml libxmlb base.zstd base.systemd ];
    buildDepends = [ meson ninja pkgconf base.gperf base.gettext tools.python ];
    env = { meson_arguments = "-Dstemming=false -Dsystemd=true -Dvapi=false -Dqt=false -Dcompose=false -Dbash-completion=false -Dapt-support=false -Dgir=false -Dtools=false -Dzstd-support=true -Dblake3-support=false -Ddisplay-detection=none -Ddocs=false -Dapidocs=false -Dinstall-docs=false -Dman=false"; };
  };

  # OSTree: the repository Flatpak keeps applications and runtimes in
  # (/var/lib/flatpak/repo), and pulls them into over HTTPS with curl
  # (flatpak/ostree.sh).  The patch: a remote's keyring is what gpg
  # exports, not a pubring.gpg that Sequoia's gpg does not write.
  ostree = mkSystemPackage {
    name = "ostree";
    source = sources.ostree;
    script = ./flatpak/ostree.sh;
    depends = [ glibc base.glib tools.xz base.zlib base.e2fsprogs base.curl gpgme libgpg-error base.libarchive base.openssl base.util-linux base.systemd ];
    buildDepends = [ pkgconf ];
    env = { patches = [ ../files/ostree/remote-gpg-import-export-the-keyring.patch ]; };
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
  # that hands it files (FUSE).  What it shows the person, and what it
  # asks the desktop, is its backend's: GTK's, below.  Pictures an
  # application hands it are checked in a bubblewrap sandbox; sounds are
  # not checked, which would take GStreamer's WAV plugin.
  xdg-desktop-portal = mkSystemPackage {
    name = "xdg-desktop-portal";
    source = sources.xdg-desktop-portal;
    script = ./meson.sh;
    depends = [ glibc base.glib json-glib desktop.libfuse3 desktop.gdk-pixbuf gstreamer gst-plugins-base desktop.pipewire base.systemd flatpak bubblewrap ];
    buildDepends = [ meson ninja pkgconf tools.python base.gettext ];
    env = { meson_arguments = "-Dflatpak-interfaces=enabled -Dgeoclue=disabled -Dgudev=disabled -Dsystemd=enabled -Ddocumentation=disabled -Dtests=disabled -Dinstalled-tests=false -Dman-pages=disabled -Dsandboxed-image-validation=enabled -Dsandboxed-sound-validation=disabled"; };
  };

  # ---- The portal's backend: GTK's ----------------------------------------------
  # niri has no backend of its own.  GTK's is GTK 3, on the text stack
  # and gdk-pixbuf the extension has already (docs/flatpak.md).

  # libepoxy: finds OpenGL's functions when a program runs (GTK 3 draws
  # with it).  EGL only: no X11.
  libepoxy = mkSystemPackage {
    name = "libepoxy";
    source = sources.libepoxy;
    script = ./meson.sh;
    depends = [ glibc desktop.mesa ];
    buildDepends = [ meson ninja pkgconf ];
    env = { meson_arguments = "-Dglx=no -Degl=yes -Dx11=false -Dtests=false -Ddocs=false"; };
  };

  # ATK, the accessibility interfaces GTK 3 links.  Of at-spi2-core, ATK
  # alone (atk_only): GTK 3 hands them to a screen reader through
  # at-spi2-core's bridge on X11 only, so on Wayland nothing else of it
  # would be used.  libxml2: its build asks for it whatever it builds.
  atk = mkSystemPackage {
    name = "atk";
    source = sources.at-spi2-core;
    script = ./meson.sh;
    depends = [ glibc base.glib ];
    buildDepends = [ meson ninja pkgconf desktop.libxml2 ];
    env = { meson_arguments = "-Datk_only=true -Dintrospection=disabled -Ddocs=false"; };
  };

  # GTK 3, Wayland only.  Nothing printed but to a file (no CUPS), the
  # input methods built into the library (a module would need a cache that
  # only an install on a running system makes, as gdk-pixbuf's loaders).
  # Its file chooser reads its settings through GSettings: the desktop
  # extension compiles its schemas (gsettings_schemas).
  gtk3 = mkSystemPackage {
    name = "gtk3";
    source = sources.gtk3;
    script = ./meson.sh;
    depends = [
      glibc base.glib desktop.cairo desktop.pango desktop.harfbuzz desktop.fribidi desktop.fontconfig desktop.freetype
      desktop.gdk-pixbuf desktop.libxkbcommon desktop.wayland libepoxy atk
    ];
    buildDepends = [ meson ninja pkgconf tools.python base.gettext desktop.wayland-protocols ];
    env = { meson_arguments = "-Dx11_backend=false -Dwayland_backend=true -Dbroadway_backend=false -Dprint_backends=file -Dcolord=no -Dcloudproviders=false -Dtracker3=false -Dprofiler=false -Dbuiltin_immodules=all -Dintrospection=false -Dgtk_doc=false -Dman=false -Ddemos=false -Dexamples=false -Dtests=false -Dinstalled_tests=false"; };
  };

  # xdg-desktop-portal-gtk: the portal's backend, a user service on the
  # person's session bus.  The app chooser, without which the portal has
  # no OpenURI; the file chooser, notifications (to DMS's), and the rest
  # (flatpak/xdg-desktop-portal-gtk.sh); and the portal's configuration,
  # which names it.
  xdg-desktop-portal-gtk = mkSystemPackage {
    name = "xdg-desktop-portal-gtk";
    source = sources.xdg-desktop-portal-gtk;
    script = ./flatpak/xdg-desktop-portal-gtk.sh;
    depends = [ glibc base.glib gtk3 ];
    buildDepends = [ meson ninja pkgconf tools.python base.gettext xdg-desktop-portal ];
  };

in
{
  inherit libgpg-error libassuan sqlite sequoia-chameleon-gnupg gpgme;
  inherit json-glib libseccomp libfyaml libxmlb appstream ostree bubblewrap xdg-dbus-proxy python-pyparsing;
  inherit flatpak gstreamer gst-plugins-base xdg-desktop-portal;
  inherit libepoxy atk gtk3 xdg-desktop-portal-gtk;
}
