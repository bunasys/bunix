//! `bunix tools`: Homebrew and Nix, each added and taken away by one
//! command, in the words of `bunix ext`.
//!
//! A tool is not part of bunix: it comes from its makers, as they publish
//! it, and lives outside /usr (/opt/homebrew, /nix).  What is here is what
//! a person would otherwise have to know of bunix to install it: which
//! extension it needs, which directory has to be theirs, what Nix's
//! installer would do that bunix does not want (sudo, nixbld users,
//! /etc/profile.d), and the order of it all.
//!
//! It runs as the person who typed it, not as root: Homebrew belongs to a
//! person, and its installer refuses root.  Each step that needs root goes
//! through run0 on its own, which asks for their password.  Nix's install
//! and removal are one such step each: this program, run again through
//! run0 (`bunix tools as-root ...`, not in the usage), so that there is
//! one password prompt for each.
//!
//! The files bunix writes in /etc for Nix (src/bunix/files/nix/) are
//! never written over, and are deleted only if nobody has changed them:
//! each is compared, byte for byte, with the copy built into this program.

use crate::ext;
use crate::install;
use crate::screen;
use std::fs::OpenOptions;
use std::io::{BufRead, BufReader, IsTerminal, Write};
use std::os::unix::fs::OpenOptionsExt;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::OnceLock;

const HOMEBREW: &str = "/opt/homebrew";
const BREW: &str = "/opt/homebrew/bin/brew";
const HOMEBREW_INSTALLER: &str = "https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh";
const HOMEBREW_UNINSTALLER: &str = "https://raw.githubusercontent.com/Homebrew/install/HEAD/uninstall.sh";
/// Homebrew's installer and the programs it pours call it by this path
/// (bunix has it since #39)
const LDD: &str = "/usr/bin/ldd";

/// Upstream's installer, only read: which release is the latest, and the
/// hash of its tarball for each machine
const NIX_INSTALLER: &str = "https://nixos.org/nix/install";
/// Where Nix is installed, as upstream's multi-user installer has it, and
/// what `nix upgrade-nix` updates later
const NIX_PROFILE: &str = "/nix/var/nix/profiles/default";
const NIX_IN_PROFILE: &str = "/nix/var/nix/profiles/default/bin/nix";
const NIX: &str = "/nix";

/// A file bunix writes in /etc for Nix, and bunix's copy of it.
struct EtcFile {
    path: &'static str,
    text: &'static str,
    /// bunix's copies in earlier releases: nobody chose them either, and
    /// they give way to this one.  When a release changes a file, the
    /// text it had goes here, or machines keep it as a person's own.
    earlier: &'static [&'static str],
}

const NIX_CONF: EtcFile = EtcFile {
    path: "/etc/nix/nix.conf",
    text: include_str!("../files/nix/nix.conf"),
    earlier: &[include_str!("../files/nix/nix.conf.0.5.5")],
};
const NIX_SOCKET: EtcFile = EtcFile {
    path: "/etc/systemd/system/nix-daemon.socket",
    text: include_str!("../files/nix/nix-daemon.socket"),
    earlier: &[],
};
const NIX_SERVICE: EtcFile = EtcFile {
    path: "/etc/systemd/system/nix-daemon.service",
    text: include_str!("../files/nix/nix-daemon.service"),
    earlier: &[],
};
/// What a machine that builds bunix itself needs of Nix besides (`bunix
/// tools add nix --builder`, docs/tools.md): a file of its own, which
/// nix.conf includes, so that nix.conf stays one file for everyone.
const NIX_BUILDER_CONF_PATH: &str = "/etc/nix/bunix-builder.conf";
const NIX_BUILDER_CONF_TEXT: &str = include_str!("../files/nix/bunix-builder.conf");
/// /bin/sh in a build: the seed's bash, in the store path
/// nix/bootstrap/sh.nix makes of it on each architecture.  It changes
/// only with the seed (nix/bootstrap/seed.nix).
#[cfg(target_arch = "aarch64")]
const SEED_SH: &str = "bx1q05b2c2kh3qzkldmri51cwgpnayg3-sh";
#[cfg(target_arch = "x86_64")]
const SEED_SH: &str = "dh5lv0hb5hvnk8zsdwhpihbjmv2m18ga-sh";

/// The file names a store path, which this program may not have in it as
/// text (nix_store): its copy says @store@, and the store is put in when
/// it is first asked for.  Kept, as an EtcFile's text lives as long as
/// the program.
fn nix_builder_conf() -> EtcFile {
    static TEXT: OnceLock<String> = OnceLock::new();
    let text = TEXT.get_or_init(|| {
        let store = nix_store().display().to_string();
        NIX_BUILDER_CONF_TEXT.replace("@store@", &store).replace("@seed-sh@", SEED_SH)
    });
    EtcFile { path: NIX_BUILDER_CONF_PATH, text, earlier: &[] }
}

/// The line bunix's nix.conf reads nix_builder_conf() with, and what a
/// person is told to add to one of their own
const NIX_BUILDER_INCLUDE: &str = "!include bunix-builder.conf";
/// Where builds unpack: nix_builder_conf()'s build-dir
const NIX_BUILDS: &str = "/nix/var/nix/builds";
const NIX_ETC_FILES: [&EtcFile; 3] = [&NIX_CONF, &NIX_SOCKET, &NIX_SERVICE];
const NIX_UNITS: [&EtcFile; 2] = [&NIX_SOCKET, &NIX_SERVICE];
/// Where the /etc files are looked at and written: this machine's /.  The
/// tests give a directory of their own instead.
const THIS_MACHINE: &str = "/";

/// `path`, an absolute path such as /etc/nix/nix.conf, under `root`
fn under(root: &Path, path: &str) -> PathBuf {
    root.join(path.trim_start_matches('/'))
}

/// /nix/store, put together where it is used: the build of a system
/// package fails on a file that has the store's path in it, as text
/// (nix/system-package.sh), and this program is one.
fn nix_store() -> PathBuf {
    Path::new(NIX).join("store")
}

// ---- The tools -----------------------------------------------------------------

struct Tool {
    name: &'static str,
    description: &'static str,
    /// extensions, each with why it is needed
    needs: &'static [(&'static str, &'static str)],
    state: fn() -> String,
    add: fn(&Tool) -> Result<(), String>,
    remove: fn(&Asked) -> Result<(), String>,
}

/// What a person said with `bunix tools remove`.
struct Asked {
    /// Nix's store as well
    purge: bool,
    /// the answer to every question
    yes: bool,
}

/// In the order they are added in.
const TOOLS: &[Tool] = &[
    Tool {
        name: "homebrew",
        description: "packages for your user, in /opt/homebrew (needs devtools)",
        needs: &[("devtools", "for git")],
        state: homebrew_state,
        add: add_homebrew,
        remove: remove_homebrew,
    },
    Tool {
        name: "nix",
        description: "the Nix package manager, latest from nixos.org, with flakes",
        needs: &[],
        state: nix_state,
        add: add_nix,
        remove: remove_nix,
    },
];

/// As wide as `bunix ext`'s column of states
const STATE_WIDTH: usize = 19;

pub fn list() -> Result<(), String> {
    let longest_name = TOOLS.iter().map(|tool| tool.name.len()).max().unwrap_or(0);
    for tool in TOOLS {
        let state = (tool.state)();
        screen::say(&format!("  {:<longest_name$}  {state:<STATE_WIDTH$}  {}", tool.name, tool.description));
    }
    screen::aside("bunix tools add <name> installs one, and bunix tools remove <name> takes it away.");
    Ok(())
}

pub fn add(words: &[&str]) -> Result<(), String> {
    let mut wants_builder = false;
    let mut names = Vec::new();
    for word in words {
        match *word {
            "--builder" => wants_builder = true,
            option if option.starts_with('-') => {
                return Err(format!("bunix tools add takes names, and --builder with nix; not {option}."));
            }
            name => names.push(name),
        }
    }
    if wants_builder && !names.contains(&"nix") {
        return Err("--builder is Nix's:  bunix tools add nix --builder".to_string());
    }
    for tool in tools_named(&names)? {
        (tool.add)(tool)?;
    }
    if wants_builder {
        add_nix_builder()?;
    }
    Ok(())
}

pub fn remove(words: &[&str]) -> Result<(), String> {
    let mut asked = Asked { purge: false, yes: false };
    let mut names = Vec::new();
    for word in words {
        match *word {
            "--purge" => asked.purge = true,
            "--yes" => asked.yes = true,
            option if option.starts_with('-') => {
                return Err(format!("bunix tools remove takes --purge and --yes, not {option}."));
            }
            name => names.push(name),
        }
    }
    for tool in tools_named(&names)? {
        (tool.remove)(&asked)?;
    }
    Ok(())
}

/// The tools by these names, in the table's order; every name is checked
/// before anything is done.
fn tools_named(names: &[&str]) -> Result<Vec<&'static Tool>, String> {
    if names.is_empty() {
        return Err(format!("Which tool?  There are: {}.", known_names()));
    }
    for name in names {
        if *name == "git" {
            return Err("git is not a tool of its own: it comes with the devtools extension.\n\
                        Turn that on:  bunix ext enable devtools"
                .to_string());
        }
        let is_known = TOOLS.iter().any(|tool| tool.name == *name);
        if !is_known {
            return Err(format!("There is no tool named {name}.\nThere are: {}.", known_names()));
        }
    }
    Ok(TOOLS.iter().filter(|tool| names.contains(&tool.name)).collect())
}

fn known_names() -> String {
    TOOLS.iter().map(|tool| tool.name).collect::<Vec<&str>>().join(", ")
}

/// Turns on, through run0, each extension the tool needs that is off.
fn turn_on_what_it_needs(tool: &Tool) -> Result<(), String> {
    for (extension, why) in tool.needs {
        if ext::is_on(extension) {
            screen::aside(&format!("{} needs the {extension} extension, {why}: it is on already.", tool.name));
            continue;
        }
        screen::step(&format!("{} needs the {extension} extension, {why}: turning it on", tool.name));
        run_this_program_as_root(&["ext", "enable", extension])
            .map_err(|_| format!("The {extension} extension could not be turned on: why is said above."))?;
        // ext enable may have downloaded it with a newer bunix, which
        // brings it only once that has started
        if !ext::is_on(extension) {
            return Err(format!(
                "{} needs {extension}, which is on only after the restart.\n\
                 Restart (systemctl reboot), then:  bunix tools add {}",
                tool.name, tool.name
            ));
        }
    }
    Ok(())
}

// ---- Homebrew --------------------------------------------------------------------

fn homebrew_state() -> String {
    if !Path::new(BREW).exists() {
        return "off".to_string();
    }
    match (owner_of(HOMEBREW), own_name()) {
        (Some(owner), Ok(me)) if owner != me => format!("on ({owner}'s)"),
        _ => "on".to_string(),
    }
}

fn add_homebrew(tool: &Tool) -> Result<(), String> {
    refuse_root_for_homebrew()?;
    let me = own_name()?;
    if let Some(owner) = owner_of(HOMEBREW)
        && owner != me
    {
        return Err(format!("{HOMEBREW} is {owner}'s: Homebrew is theirs on this machine.  Nothing was changed."));
    }
    if Path::new(BREW).exists() {
        screen::done("homebrew is installed already.");
        return Ok(());
    }
    if !Path::new(LDD).exists() {
        return Err("This bunix has no ldd, which Homebrew needs.  Update first:  bunix update".to_string());
    }
    let architecture = std::env::consts::ARCH;
    let homebrew_runs_here = architecture == "aarch64" || architecture == "x86_64";
    if !homebrew_runs_here {
        return Err(format!("Homebrew runs on aarch64 and x86_64, and this machine is {architecture}."));
    }

    screen::heading("Installing Homebrew");
    turn_on_what_it_needs(tool)?;
    // Theirs, so that its installer needs no sudo, which bunix does not
    // have.  (Made once: a directory that is theirs already asks nothing.)
    if owner_of(HOMEBREW).is_none() {
        screen::step(&format!("making {HOMEBREW} yours"));
        let group = own_group()?;
        run_as_root(&["/usr/bin/install", "-d", "-o", &me, "-g", &group, "-m", "0755", HOMEBREW])
            .map_err(|why| format!("{HOMEBREW} could not be made: {why}"))?;
    }

    screen::step("running Homebrew's installer");
    let installer = cache_directory()?.join("homebrew-install.sh");
    install::download(HOMEBREW_INSTALLER, &installer)?;
    let installed = Command::new("/usr/bin/bash")
        .arg(&installer)
        .arg(format!("--path={HOMEBREW}"))
        .env("NONINTERACTIVE", "1")
        .status()
        .map_err(|error| format!("Cannot run bash: {error}."))?;
    if !installed.success() {
        return Err("Homebrew's installer stopped before it was done; what it said is above.\n\
                    Running it again is safe, as it picks up where it stopped:  bunix tools add homebrew"
            .to_string());
    }

    // Completions its packages bring, linked where fish finds them
    // (/usr/share/fish/vendor_conf.d/homebrew.fish): the installer may
    // leave them unlinked.  Nothing is lost without them.
    let linked = Command::new(BREW).args(["completions", "link"]).status();
    if !matches!(linked, Ok(status) if status.success()) {
        screen::aside("brew completions link did not work: brew's completions may be missing in fish.");
    }

    screen::done(&format!("Homebrew is installed in {HOMEBREW}."));
    // Only fish puts it on PATH, and only for its owner: login-environment
    // is every user's, root's too (homebrew.fish says why).
    screen::aside("brew is on PATH in fish from its next start, for you alone.  In this one:  exec fish");
    screen::aside("bash, in ~/.bashrc:  eval \"$(/opt/homebrew/bin/brew shellenv)\"");
    Ok(())
}

fn remove_homebrew(asked: &Asked) -> Result<(), String> {
    if !Path::new(BREW).exists() {
        screen::done("homebrew is not installed.");
        return Ok(());
    }
    refuse_root_for_homebrew()?;
    let me = own_name()?;
    if let Some(owner) = owner_of(HOMEBREW)
        && owner != me
    {
        return Err(format!("Homebrew in {HOMEBREW} is {owner}'s: only they can remove it.  Nothing was changed."));
    }

    // What goes with it is asked about first; Homebrew alone is not.  A
    // brew that cannot say what it has may have anything: that is asked.
    let formulae = count_listed_by_brew("--formula");
    let casks = count_listed_by_brew("--cask");
    let takes_more_than_homebrew = match (formulae, casks) {
        (Some(formulae), Some(casks)) => formulae + casks > 0,
        _ => true,
    };
    if takes_more_than_homebrew {
        let what_goes = match (formulae, casks) {
            (Some(formulae), Some(casks)) => format!(
                "Homebrew and the {} and {} installed with it",
                counted(formulae, "formula", "formulae"),
                counted(casks, "cask", "casks")
            ),
            _ => "Homebrew and whatever is installed with it (brew list could not say)".to_string(),
        };
        if !person_agrees(&what_goes, asked)? {
            screen::done("Nothing was removed.");
            return Ok(());
        }
    }

    screen::heading("Removing Homebrew");
    screen::step("running Homebrew's uninstaller");
    let uninstaller = cache_directory()?.join("homebrew-uninstall.sh");
    install::download(HOMEBREW_UNINSTALLER, &uninstaller)?;
    let failed_elsewhere = run_homebrew_uninstaller(&uninstaller)?;
    if failed_elsewhere || Path::new(BREW).exists() {
        return Err("Homebrew's uninstaller could not remove all of Homebrew; what it said is above.".to_string());
    }

    // Homebrew on Linux links lib/ld.so to the system's loader, and its
    // uninstaller leaves that link, as it removes only links that point
    // nowhere.  It is Homebrew's, and goes with it.
    let loader_link = Path::new(HOMEBREW).join("lib/ld.so");
    if loader_link.is_symlink() {
        let _ = std::fs::remove_file(&loader_link);
        let _ = std::fs::remove_dir(Path::new(HOMEBREW).join("lib"));
    }

    // /opt/homebrew itself is root's to remove, as /opt is root's.  What
    // is left in it is not Homebrew's to know of, and stays.
    let left: Vec<String> = match std::fs::read_dir(HOMEBREW) {
        Ok(entries) => entries.flatten().map(|entry| entry.path().display().to_string()).collect(),
        Err(_) => Vec::new(),
    };
    if !left.is_empty() {
        screen::done("Homebrew is removed.");
        screen::aside(&format!("{HOMEBREW} stays, with what is left in it:"));
        for path in &left {
            screen::aside(&format!("  {path}"));
        }
        return Ok(());
    }
    if Path::new(HOMEBREW).exists() {
        run_as_root(&["/usr/bin/rmdir", HOMEBREW]).map_err(|why| format!("{HOMEBREW} could not be removed: {why}"))?;
    }
    screen::done("Homebrew is removed.");
    Ok(())
}

fn refuse_root_for_homebrew() -> Result<(), String> {
    if crate::runs_as_root() {
        return Err("Homebrew belongs to a person: run this as yourself, without run0.".to_string());
    }
    Ok(())
}

/// Runs it with its output shown as it comes, but for the lines it says
/// only because this is bunix (is_said_only_on_bunix).  Says whether a
/// step failed other than the removal of /opt/homebrew, which bunix does
/// after it.
fn run_homebrew_uninstaller(uninstaller: &Path) -> Result<bool, String> {
    // its output and its errors through one pipe, in the order they came
    let (reader, writer) = std::io::pipe().map_err(|error| format!("Cannot make a pipe: {error}."))?;
    let writer_again = writer.try_clone().map_err(|error| format!("Cannot make a pipe: {error}."))?;
    let mut running = Command::new("/usr/bin/bash")
        .arg(uninstaller)
        .arg(format!("--path={HOMEBREW}"))
        .env("NONINTERACTIVE", "1")
        .stdin(Stdio::null())
        .stdout(writer)
        .stderr(writer_again)
        .spawn()
        .map_err(|error| format!("Cannot run bash: {error}."))?;

    let lines = BufReader::new(reader).lines().map_while(Result::ok);
    let another_step_failed = show_uninstaller_output(lines, &mut |line| screen::say(line));
    let _ = running.wait();
    // Its exit status is not looked at: it fails whenever /opt/homebrew
    // cannot be removed, which on bunix it never can.
    Ok(another_step_failed)
}

/// What Homebrew's uninstaller says that is not so on bunix.  It tries to
/// remove /opt/homebrew, which only root can in /opt, and fails (bunix
/// does it after, through run0).  It then says to run it again with sudo,
/// which bunix does not have; and at its end it runs /usr/bin/sudo -k,
/// which is not there.  Only those lines: one that only has "sudo" in a
/// path, as a formula named sudo-rs has, is not one of them.
fn is_said_only_on_bunix(line: &str) -> bool {
    let is_the_prefix_removed =
        line.ends_with(&format!("rmdir {HOMEBREW}")) || line.contains(&format!("failed to remove '{HOMEBREW}'"));
    let is_the_missing_sudo = line.contains("/usr/bin/sudo");
    let is_rerun_with_sudo = line.contains("rerun this script with `sudo`");
    is_the_prefix_removed || is_the_missing_sudo || is_rerun_with_sudo
}

/// Shows (`show`) each line but those is_said_only_on_bunix leaves out,
/// as they come.  Says whether a step failed other than the removal of
/// /opt/homebrew.
fn show_uninstaller_output(lines: impl Iterator<Item = String>, show: &mut impl FnMut(&str)) -> bool {
    let mut another_step_failed = false;
    for line in lines {
        if is_said_only_on_bunix(&line) {
            continue;
        }
        if is_a_failed_step(&line) {
            another_step_failed = true;
        }
        // It says so whenever a step failed, the removal of /opt/homebrew
        // too: true only when another one did.
        let says_it_failed_in_part = line.contains("Homebrew partially uninstalled");
        if says_it_failed_in_part && !another_step_failed {
            continue;
        }
        show(&line);
    }
    another_step_failed
}

fn is_a_failed_step(line: &str) -> bool {
    line.contains("Failed during:") || line.contains("Failed to delete")
}

/// None when brew cannot say: it does not run, or fails.
fn count_listed_by_brew(kind: &str) -> Option<usize> {
    let listed = Command::new(BREW).args(["list", kind]).stderr(Stdio::null()).output().ok()?;
    if !listed.status.success() {
        return None;
    }
    Some(String::from_utf8_lossy(&listed.stdout).split_whitespace().count())
}

fn counted(count: usize, one: &str, many: &str) -> String {
    if count == 1 { format!("1 {one}") } else { format!("{count} {many}") }
}

// ---- Nix ---------------------------------------------------------------------------

fn nix_state() -> String {
    if Path::new(NIX_IN_PROFILE).exists() {
        return match installed_nix_version() {
            Some(version) => format!("on, {version}"),
            None => "on".to_string(),
        };
    }
    "off".to_string()
}

/// From the name of the store path the profile's nix is in:
/// /nix/store/<hash>-nix-2.36.0/bin/nix
fn installed_nix_version() -> Option<String> {
    let program = std::fs::canonicalize(NIX_IN_PROFILE).ok()?;
    let store_path = program.parent()?.parent()?.file_name()?.to_string_lossy().into_owned();
    let (_hash, name) = store_path.split_once('-')?;
    name.strip_prefix("nix-").map(str::to_string)
}

fn add_nix(_tool: &Tool) -> Result<(), String> {
    let missing = etc_files_to_write(Path::new(THIS_MACHINE), &NIX_ETC_FILES);
    say_how_etc_files_differ(&NIX_ETC_FILES, "bunix tools add nix");

    if Path::new(NIX_IN_PROFILE).exists() {
        let version = installed_nix_version().unwrap_or_default();
        screen::done(&format!("nix is installed already: {version}"));
        screen::aside("run0 nix upgrade-nix updates it.");
        if missing.is_empty() {
            return Ok(());
        }
        let names: Vec<&str> = missing.iter().map(|file| file.path).collect();
        screen::step(&format!("writing what is missing: {}", names.join(", ")));
        return run_this_program_as_root(&["tools", "as-root", "repair-nix"])
            .map_err(|_| "Nix's files could not be written: why is said above.".to_string());
    }

    let cache = cache_directory()?;
    let installer = cache.join("nix-install");
    install::download(NIX_INSTALLER, &installer)?;
    let installer_text = std::fs::read_to_string(&installer)
        .map_err(|error| format!("Cannot read {}: {error}.", installer.display()))?;
    let release = read_nix_installer(&installer_text, std::env::consts::ARCH)?;

    screen::heading(&format!("Installing Nix {}", release.version));
    screen::step("downloading it from releases.nixos.org");
    let tarball = cache.join(format!("nix-{}-{}-linux.tar.xz", release.version, std::env::consts::ARCH));
    install::download(&release.url, &tarball)?;
    let downloaded_sha256 = install::sha256_of(&tarball)?;
    if downloaded_sha256 != release.sha256 {
        return Err(format!(
            "What {} gave is not the release {NIX_INSTALLER} names.\n\
             Its SHA-256 is {downloaded_sha256}, and the installer says {}.\n\
             Nothing was installed.",
            release.url, release.sha256
        ));
    }

    screen::step("putting it in /nix, and starting its daemon, as root");
    let tarball_path = tarball.to_string_lossy().into_owned();
    run_this_program_as_root(&["tools", "as-root", "install-nix", &tarball_path, &release.sha256])
        .map_err(|_| "Nix could not be installed: why is said above.".to_string())?;
    screen::done(&format!("Nix {} is installed, with its daemon.", release.version));
    screen::aside("nix is on PATH from the next login.  In this shell, fish:");
    screen::aside("  fish_add_path /nix/var/nix/profiles/default/bin ~/.nix-profile/bin");
    screen::aside("bash:  export PATH=$HOME/.nix-profile/bin:/nix/var/nix/profiles/default/bin:$PATH");
    Ok(())
}

/// `--builder`: what builds of bunix itself need, in nix_builder_conf(),
/// after Nix is installed.
fn add_nix_builder() -> Result<(), String> {
    let root = Path::new(THIS_MACHINE);
    let builder_conf = nix_builder_conf();
    // one somebody changed counts: it is never written over
    let state = etc_file_state(root, &builder_conf);
    let has_settings = matches!(state, EtcFileState::BunixCopy | EtcFileState::Changed);
    let has_build_directory = Path::new(NIX_BUILDS).is_dir();
    let is_set_up = has_settings && has_build_directory;
    if is_set_up {
        screen::done(&format!("Nix builds bunix already, with {NIX_BUILDER_CONF_PATH}."));
    } else {
        screen::step("setting Nix up to build bunix: its cache, its /bin/sh, and builds on the disk");
        run_this_program_as_root(&["tools", "as-root", "nix-builder"])
            .map_err(|_| "Nix could not be set up to build bunix: why is said above.".to_string())?;
    }
    say_how_etc_files_differ(&[&builder_conf], "bunix tools add nix --builder");
    if !nix_conf_reads_builder_conf(root) {
        return Err(format!(
            "{} does not read {NIX_BUILDER_CONF_PATH}: Nix cannot build bunix until it does.\n\
             Add this line to it:  {NIX_BUILDER_INCLUDE}\n\
             then:  run0 systemctl restart nix-daemon.service",
            NIX_CONF.path
        ));
    }
    screen::done("Nix can build bunix.  In a clone of bunasys/bunix:  tools/build.sh");
    Ok(())
}

/// `include` or `!include`, of the file by its name or its whole path
fn nix_conf_reads_builder_conf(root: &Path) -> bool {
    let Ok(text) = std::fs::read_to_string(under(root, NIX_CONF.path)) else {
        return false;
    };
    text.lines().any(|line| {
        let Some(included) = line.trim().trim_start_matches('!').strip_prefix("include") else {
            return false;
        };
        let included = included.trim();
        included == "bunix-builder.conf" || included == NIX_BUILDER_CONF_PATH
    })
}

/// The release upstream's installer installs on this architecture.
#[derive(Debug)]
struct NixRelease {
    version: String,
    sha256: String,
    url: String,
}

/// What https://nixos.org/nix/install says, read and not run: in its
/// `case "$(uname -s).$(uname -m)"`, the line `Linux.<architecture>)`,
/// then `hash=` and `path=` before `;;`; and the release's version in
/// its `url=https://releases.nixos.org/nix/nix-<version>/...` line.  If
/// it is laid out otherwise, nothing is guessed.
fn read_nix_installer(installer: &str, architecture: &str) -> Result<NixRelease, String> {
    let not_as_read =
        |what: &str| format!("{NIX_INSTALLER} is not laid out as bunix reads it: {what}.\nNothing was installed.");

    let case_line = format!("Linux.{architecture})");
    let mut lines = installer.lines().map(str::trim).skip_while(|line| *line != case_line);
    if lines.next().is_none() {
        return Err(not_as_read(&format!("it has no line {case_line}")));
    }
    let mut sha256 = None;
    let mut path = None;
    for line in lines.take_while(|line| *line != ";;") {
        if let Some(value) = line.strip_prefix("hash=") {
            sha256 = Some(value);
        }
        if let Some(value) = line.strip_prefix("path=") {
            path = Some(value);
        }
    }
    let (Some(sha256), Some(path)) = (sha256, path) else {
        return Err(not_as_read(&format!("no hash= and path= for {case_line}")));
    };
    let is_a_sha256 = sha256.len() == 64 && sha256.chars().all(|character| character.is_ascii_hexdigit());
    if !is_a_sha256 {
        return Err(not_as_read(&format!("{sha256} is not a SHA-256")));
    }

    let releases = "url=https://releases.nixos.org/nix/nix-";
    let version = installer
        .lines()
        .find_map(|line| line.trim().strip_prefix(releases))
        .and_then(|rest| rest.split_once('/'))
        .map(|(version, _rest)| version)
        .ok_or_else(|| not_as_read("no release URL"))?;
    // It becomes part of paths and of a URL.
    let is_a_version =
        !version.is_empty() && version.chars().all(|character| character.is_ascii_alphanumeric() || character == '.');
    if !is_a_version {
        return Err(not_as_read(&format!("{version} is not a version")));
    }
    let tarball = format!("nix-{version}-{architecture}-linux.tar.xz");
    let path_is_that_tarball = path.rsplit('/').next() == Some(tarball.as_str());
    if !path_is_that_tarball {
        return Err(not_as_read(&format!("its tarball for {architecture} is {path}, not {tarball}")));
    }
    Ok(NixRelease {
        version: version.to_string(),
        sha256: sha256.to_string(),
        url: format!("https://releases.nixos.org/nix/nix-{version}/{tarball}"),
    })
}

fn remove_nix(asked: &Asked) -> Result<(), String> {
    // Its units count too: an install cut short, or a profile removed by
    // hand, leaves them listening for a daemon that is not there.
    let has_nix = Path::new(NIX_IN_PROFILE).exists();
    let is_installed = has_nix || has_bunix_units(Path::new(THIS_MACHINE));
    let has_something_to_purge = Path::new(NIX).exists() || Path::new("/etc/nix").exists();
    let is_purged = asked.purge && has_something_to_purge;
    if !is_installed && !is_purged {
        screen::done("nix is not installed.");
        return Ok(());
    }
    if asked.purge {
        let what_goes = format!("the Nix store, {} in /nix, and /etc/nix", size_of(NIX));
        if !person_agrees(&what_goes, asked)? {
            screen::done("Nothing was removed.");
            return Ok(());
        }
    }
    screen::heading("Removing Nix");
    let mut words = vec!["tools", "as-root", "remove-nix"];
    if asked.purge {
        words.push("--purge");
    }
    run_this_program_as_root(&words).map_err(|_| "Nix could not be removed: why is said above.".to_string())
}

// ---- Nix, as root --------------------------------------------------------------------

/// `bunix tools as-root ...`: the steps of Nix's install and removal that
/// need root, run by add_nix and remove_nix through run0.
pub fn as_root(words: &[&str]) -> Result<(), String> {
    if !crate::runs_as_root() {
        return Err("bunix tools as-root is run by bunix tools, as root.".to_string());
    }
    match words {
        ["install-nix", tarball, sha256] => install_nix(Path::new(tarball), sha256),
        ["repair-nix"] => {
            let written = write_etc_files(Path::new(THIS_MACHINE), &NIX_ETC_FILES)?;
            if written { start_nix_daemon() } else { Ok(()) }
        }
        ["nix-builder"] => {
            make_directory_if_missing(Path::new(NIX_BUILDS), 0o755)?;
            let written = write_etc_files(Path::new(THIS_MACHINE), &[&nix_builder_conf()])?;
            if !written {
                return Ok(());
            }
            // the daemon reads nix.conf as it starts
            run(Command::new("systemctl").args(["try-restart", "nix-daemon.service"]))
                .map_err(|why| format!("nix-daemon.service could not be restarted: {why}"))
        }
        ["remove-nix"] => uninstall_nix(false),
        ["remove-nix", "--purge"] => uninstall_nix(true),
        _ => Err("That is no step of bunix tools as-root.".to_string()),
    }
}

/// What upstream's multi-user installer does with the tarball, the bunix
/// way: no nixbld users, no sudo, nothing in /etc/profile.d.
fn install_nix(tarball: &Path, sha256: &str) -> Result<(), String> {
    // One directory for each run, so that two at once do not empty each
    // other's.
    let work = Path::new(install::WORK).join(format!("nix-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&work);
    install::make_work_directory(&work)?;
    let installed = check_and_install_nix(tarball, sha256, &work);
    let _ = std::fs::remove_dir_all(&work);
    installed
}

/// The tarball is in a directory of the person's, where anything of
/// theirs could change it between a check and its use: root copies it
/// into its own directory first, and checks and unpacks only that copy.
fn check_and_install_nix(tarball: &Path, sha256: &str, work: &Path) -> Result<(), String> {
    let copy = work.join("nix.tar.xz");
    std::fs::copy(tarball, &copy).map_err(|error| format!("Cannot copy {}: {error}.", tarball.display()))?;
    if install::sha256_of(&copy)? != sha256 {
        return Err(format!("{} is not what was downloaded and checked.  Nothing was installed.", tarball.display()));
    }
    let unpacked_into = work.join("unpacked");
    std::fs::create_dir(&unpacked_into)
        .map_err(|error| format!("Cannot make {}: {error}.", unpacked_into.display()))?;
    unpack_and_install_nix(&copy, &unpacked_into)
}

fn unpack_and_install_nix(tarball: &Path, work: &Path) -> Result<(), String> {
    run(Command::new("tar").arg("-xJf").arg(tarball).arg("-C").arg(work))
        .map_err(|why| format!("Cannot unpack {}: {why}", tarball.display()))?;
    // nix-<version>-<architecture>-linux/, with store/, .reginfo and the
    // installer, which names the store path of Nix itself
    let unpacked = std::fs::read_dir(work)
        .ok()
        .and_then(|mut entries| entries.next())
        .and_then(Result::ok)
        .map(|entry| entry.path())
        .ok_or_else(|| "The tarball has nothing in it.".to_string())?;
    let nix = nix_store_path_in(&unpacked)?;

    make_directory_if_missing(Path::new(NIX), 0o755)?;
    // As upstream's, less its nixbld group: sticky, so that nobody removes
    // what another put there.
    make_directory_if_missing(&nix_store(), 0o1775)?;
    copy_store_paths(&unpacked.join("store"))?;
    write_etc_files(Path::new(THIS_MACHINE), &NIX_ETC_FILES)?;

    screen::step("registering it in Nix's database, and making it the default profile's");
    let reginfo = std::fs::File::open(unpacked.join(".reginfo"))
        .map_err(|error| format!("Cannot read the tarball's .reginfo: {error}."))?;
    run(Command::new(nix.join("bin/nix-store")).arg("--load-db").stdin(reginfo))
        .map_err(|why| format!("Nix's database could not be loaded: {why}"))?;
    run(Command::new(nix.join("bin/nix-env")).args(["--profile", NIX_PROFILE, "-i"]).arg(&nix))
        .map_err(|why| format!("Nix could not be put in {NIX_PROFILE}: {why}"))?;
    start_nix_daemon()
}

/// The tarball's installer says it: nix="/nix/store/<hash>-nix-<version>"
fn nix_store_path_in(unpacked: &Path) -> Result<PathBuf, String> {
    let installer = std::fs::read_to_string(unpacked.join("install"))
        .map_err(|error| format!("Cannot read the tarball's installer: {error}."))?;
    let named = installer
        .lines()
        .find_map(|line| line.strip_prefix("nix=\""))
        .and_then(|rest| rest.strip_suffix('"'))
        .ok_or_else(|| "The tarball's installer does not name Nix's store path.".to_string())?;
    let store_prefix = format!("{}/", nix_store().display());
    let name = named.strip_prefix(&store_prefix).unwrap_or_default();
    let is_a_store_path = !name.is_empty() && !name.contains('/') && unpacked.join("store").join(name).is_dir();
    if !is_a_store_path {
        return Err(format!("The tarball's installer names {named}, which the tarball does not have."));
    }
    Ok(PathBuf::from(named))
}

fn make_directory_if_missing(directory: &Path, mode: u32) -> Result<(), String> {
    if directory.exists() {
        return Ok(());
    }
    std::fs::create_dir(directory)
        .and_then(|()| std::fs::set_permissions(directory, std::fs::Permissions::from_mode(mode)))
        .map_err(|error| format!("Cannot make {}: {error}.", directory.display()))
}

/// Each store path of the tarball that the store does not have, root's
/// and read-only.  Copied beside its place first and renamed into it: a
/// copy cut short is never taken for the path, and a path that is there
/// is kept.
fn copy_store_paths(unpacked_store: &Path) -> Result<(), String> {
    let entries =
        std::fs::read_dir(unpacked_store).map_err(|error| format!("Cannot read the tarball's store: {error}."))?;
    for entry in entries.flatten() {
        let name = entry.file_name().to_string_lossy().into_owned();
        let in_store = nix_store().join(&name);
        if in_store.symlink_metadata().is_ok() {
            continue;
        }
        let being_copied = nix_store().join(format!(".bunix-copy-{name}"));
        let _ = std::fs::remove_dir_all(&being_copied);
        let cannot_copy = |why: String| format!("Cannot copy {name} into the store: {why}");
        let mut copy = Command::new("cp");
        copy.args(["-RP", "--preserve=mode,timestamps"]).arg(entry.path()).arg(&being_copied);
        run(&mut copy).map_err(cannot_copy)?;
        run(Command::new("chmod").args(["-R", "ugo-w"]).arg(&being_copied)).map_err(cannot_copy)?;
        std::fs::rename(&being_copied, &in_store).map_err(|error| cannot_copy(error.to_string()))?;
    }
    Ok(())
}

fn start_nix_daemon() -> Result<(), String> {
    run(Command::new("systemctl").arg("daemon-reload")).map_err(|why| format!("systemd could not reload: {why}"))?;
    run(Command::new("systemctl").args(["enable", "--now", "nix-daemon.socket"]))
        .map_err(|why| format!("nix-daemon.socket could not be enabled: {why}"))
}

/// Reverses install_nix, and keeps the store unless it is purged.
fn uninstall_nix(purge: bool) -> Result<(), String> {
    // (units that are not there are nothing to disable)
    let _ = Command::new("systemctl")
        .args(["disable", "--now", "nix-daemon.socket", "nix-daemon.service"])
        .stderr(Stdio::null())
        .status();
    let mut kept = Vec::new();
    for unit in NIX_UNITS {
        match etc_file_state(Path::new(THIS_MACHINE), unit) {
            EtcFileState::Missing => {}
            EtcFileState::BunixCopy | EtcFileState::EarlierBunixCopy => {
                std::fs::remove_file(unit.path).map_err(|error| format!("Cannot remove {}: {error}.", unit.path))?;
            }
            EtcFileState::Changed => kept.push(unit.path),
        }
    }
    let _ = Command::new("systemctl").arg("daemon-reload").status();
    remove_default_profile()?;

    if purge {
        for directory in [NIX, "/etc/nix"] {
            let removed = std::fs::remove_dir_all(directory);
            if let Err(error) = removed
                && error.kind() != std::io::ErrorKind::NotFound
            {
                return Err(format!("Cannot remove {directory}: {error}."));
            }
        }
        screen::done("Nix is removed, with /nix and /etc/nix.");
    } else {
        let store = nix_store().display().to_string();
        screen::done(&format!("Nix is removed.  Its store stays, {} in {store}:", size_of(&store)));
        screen::aside(
            "bunix tools add nix takes up what is in it again.  To delete it:  bunix tools remove nix --purge",
        );
    }
    for path in &kept {
        screen::aside(&format!("{path} stays, stopped and disabled: it was changed here."));
    }
    screen::aside("People's ~/.nix-profile links point into what was removed.");
    Ok(())
}

/// The links /nix/var/nix/profiles/default and default-<n>-link: with
/// them goes nix from PATH.
fn remove_default_profile() -> Result<(), String> {
    let profiles = Path::new(NIX_PROFILE).parent().unwrap_or(Path::new("/"));
    let Ok(entries) = std::fs::read_dir(profiles) else {
        return Ok(());
    };
    for entry in entries.flatten() {
        let name = entry.file_name().to_string_lossy().into_owned();
        let is_the_profile = name == "default";
        let is_a_generation = name.starts_with("default-") && name.ends_with("-link");
        let is_a_link = entry.file_type().is_ok_and(|kind| kind.is_symlink());
        if (is_the_profile || is_a_generation) && is_a_link {
            std::fs::remove_file(entry.path())
                .map_err(|error| format!("Cannot remove {}: {error}.", entry.path().display()))?;
        }
    }
    Ok(())
}

// ---- Nix's files in /etc ---------------------------------------------------------

enum EtcFileState {
    Missing,
    BunixCopy,
    /// a copy an earlier bunix wrote: nobody chose it, and it goes when
    /// this bunix's is written
    EarlierBunixCopy,
    Changed,
}

fn etc_file_state(root: &Path, file: &EtcFile) -> EtcFileState {
    let Ok(bytes) = std::fs::read(under(root, file.path)) else {
        return EtcFileState::Missing;
    };
    if bytes == file.text.as_bytes() {
        return EtcFileState::BunixCopy;
    }
    let is_earlier_copy = file.earlier.iter().any(|text| text.as_bytes() == bytes);
    if is_earlier_copy {
        return EtcFileState::EarlierBunixCopy;
    }
    EtcFileState::Changed
}

/// Whether bunix's own units for Nix are in /etc, as an install leaves
/// them, even one cut short.  A unit someone changed, kept after a
/// removal, is not: it is theirs.
fn has_bunix_units(root: &Path) -> bool {
    NIX_UNITS.into_iter().any(|unit| matches!(etc_file_state(root, unit), EtcFileState::BunixCopy))
}

/// What write_etc_files writes: bunix's copy where there is none, or
/// where an earlier bunix's is.
fn etc_files_to_write<'a>(root: &Path, files: &[&'a EtcFile]) -> Vec<&'a EtcFile> {
    files
        .iter()
        .copied()
        .filter(|file| matches!(etc_file_state(root, file), EtcFileState::Missing | EtcFileState::EarlierBunixCopy))
        .collect()
}

/// For each file that is not bunix's copy: that it is kept, how it
/// differs, and how to have bunix's instead.
fn say_how_etc_files_differ(files: &[&EtcFile], again: &str) {
    for file in files {
        if !matches!(etc_file_state(Path::new(THIS_MACHINE), file), EtcFileState::Changed) {
            continue;
        }
        screen::aside(&format!("{} is not bunix's copy, and stays as it is.  What bunix's has:", file.path));
        show_difference(file);
        screen::aside(&format!("To take bunix's:  run0 rm {}  and again:  {again}", file.path));
    }
}

fn show_difference(file: &EtcFile) {
    let started = Command::new("diff")
        .args(["-u", "--label", file.path, "--label", "bunix's copy", file.path, "-"])
        .stdin(Stdio::piped())
        .spawn();
    let Ok(mut diff) = started else {
        return;
    };
    if let Some(mut input) = diff.stdin.take() {
        let _ = input.write_all(file.text.as_bytes());
    }
    let _ = diff.wait();
}

/// Says whether it wrote any.  A file someone changed is never written:
/// bunix's copy goes to a new file beside it (create_new), which then
/// takes the place of what was missing or an earlier bunix's copy, at once.
fn write_etc_files(root: &Path, files: &[&EtcFile]) -> Result<bool, String> {
    let to_write = etc_files_to_write(root, files);
    for file in &to_write {
        let path = under(root, file.path);
        if let Some(directory) = path.parent() {
            std::fs::create_dir_all(directory)
                .map_err(|error| format!("Cannot make {}: {error}.", directory.display()))?;
        }
        screen::step(&format!("writing {}", file.path));
        let new_copy = under(root, &format!("{}.bunix-new", file.path));
        let _ = std::fs::remove_file(&new_copy);
        OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o644)
            .open(&new_copy)
            .and_then(|mut written| written.write_all(file.text.as_bytes()))
            .and_then(|()| std::fs::rename(&new_copy, &path))
            .map_err(|error| format!("Cannot write {}: {error}.", file.path))?;
    }
    Ok(!to_write.is_empty())
}

// ---- Of the person, and of running things ---------------------------------------------

fn own_name() -> Result<String, String> {
    answer_of(Command::new("id").arg("-un")).ok_or_else(|| "Cannot tell who runs this (id -un).".to_string())
}

fn own_group() -> Result<String, String> {
    answer_of(Command::new("id").arg("-gn"))
        .ok_or_else(|| "Cannot tell the group of who runs this (id -gn).".to_string())
}

/// Whose it is, if it is there.
fn owner_of(path: &str) -> Option<String> {
    answer_of(Command::new("stat").args(["-c", "%U", path]).stderr(Stdio::null()))
}

/// What it prints, as one trimmed line, if it succeeds.
fn answer_of(command: &mut Command) -> Option<String> {
    let output = command.output().ok()?;
    let answer = String::from_utf8_lossy(&output.stdout).trim().to_string();
    let is_an_answer = output.status.success() && !answer.is_empty();
    is_an_answer.then_some(answer)
}

/// How much is in it, in a person's units: "12 GB".  As root, all of it;
/// as anyone else, what they can read of it.
fn size_of(path: &str) -> String {
    // Its status is not looked at: du fails when it cannot read some of
    // it, and still says how much it found.
    let Ok(output) = Command::new("du").args(["-s", "--si", path]).stderr(Stdio::null()).output() else {
        return "an unknown amount".to_string();
    };
    let answer = String::from_utf8_lossy(&output.stdout);
    let size = answer.split_whitespace().next().unwrap_or_default();
    // du's "12G": a number, and a letter for its unit
    match size.char_indices().last() {
        Some((at, unit)) if unit.is_ascii_alphabetic() => format!("{} {unit}B", &size[..at]),
        _ => format!("{size} bytes"),
    }
}

/// ~/.cache/bunix, where what is downloaded for a tool is kept.
fn cache_directory() -> Result<PathBuf, String> {
    let home =
        std::env::var_os("HOME").ok_or_else(|| "HOME is not set: there is nowhere to download to.".to_string())?;
    let cache = Path::new(&home).join(".cache/bunix");
    std::fs::create_dir_all(&cache).map_err(|error| format!("Cannot make {}: {error}.", cache.display()))?;
    Ok(cache)
}

/// The person is asked about what goes beyond the tool, unless they said
/// --yes.  Without a terminal there is nobody to ask, and nothing goes.
fn person_agrees(what_goes: &str, asked: &Asked) -> Result<bool, String> {
    if asked.yes {
        return Ok(true);
    }
    if !std::io::stdin().is_terminal() {
        return Err(format!(
            "This would remove {what_goes}, and there is no terminal to ask on.\n\
             To remove it all the same, add --yes."
        ));
    }
    let mut screen = std::io::stdout();
    let _ = write!(screen, "This removes {what_goes}.  Go on? [y/N] ");
    let _ = screen.flush();
    let mut answer = String::new();
    let _ = std::io::stdin().read_line(&mut answer);
    Ok(matches!(answer.trim().to_ascii_lowercase().as_str(), "y" | "yes"))
}

/// One step that needs root, through run0, which asks for the person's
/// password (polkit: a member of wheel).
fn run_as_root(words: &[&str]) -> Result<(), String> {
    let mut run0 = Command::new("run0");
    // run0 starts a program with an environment of its own; a person's
    // wish for no colour is to go with it
    if std::env::var_os("NO_COLOR").is_some() {
        run0.arg("--setenv=NO_COLOR");
    }
    run(run0.args(words))
}

fn run_this_program_as_root(words: &[&str]) -> Result<(), String> {
    let this_program =
        std::env::current_exe().map_err(|error| format!("Cannot find this program's own file: {error}."))?;
    let mut all_words = vec![this_program.to_string_lossy().into_owned()];
    all_words.extend(words.iter().map(|word| word.to_string()));
    let all_words: Vec<&str> = all_words.iter().map(String::as_str).collect();
    run_as_root(&all_words)
}

/// Runs it, what it says shown as it comes.
fn run(command: &mut Command) -> Result<(), String> {
    let program = command.get_program().to_string_lossy().into_owned();
    let status = command.status().map_err(|error| format!("cannot run {program}: {error}."))?;
    if status.success() { Ok(()) } else { Err(format!("{program} failed ({status}).")) }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// As https://nixos.org/nix/install has it, for 2.36.0, cut short.
    const SAMPLE_NIX_INSTALLER: &str = r#"#!/bin/sh
case "$(uname -s).$(uname -m)" in
    Linux.x86_64)
        hash=c4d1aed088f62aa729823cffa3269e880de6ce6102fecb8909f2821eedb2f2eb
        path=bb3f9xxx21g0s15wcm0fpi2lll507g3p/nix-2.36.0-x86_64-linux.tar.xz
        system=x86_64-linux
        ;;
    Linux.aarch64)
        hash=ee696971de946d311699f6dd639cccc8c6734aec9a061b8e205de0ce6515e5ae
        path=r76nb4cwm5hsycf9dq8kcv63svbcxbfn/nix-2.36.0-aarch64-linux.tar.xz
        system=aarch64-linux
        ;;
    *) oops "sorry, there is no binary distribution of Nix for your platform";;
esac
if [ "${1:-}" = "--tarball-url-prefix" ]; then
    url=${2}/${path}
else
    url=https://releases.nixos.org/nix/nix-2.36.0/nix-2.36.0-$system.tar.xz
fi
"#;

    #[test]
    fn nix_installer_gives_the_release_for_this_architecture() {
        let release = read_nix_installer(SAMPLE_NIX_INSTALLER, "aarch64").unwrap();
        assert_eq!(release.version, "2.36.0");
        assert_eq!(release.sha256, "ee696971de946d311699f6dd639cccc8c6734aec9a061b8e205de0ce6515e5ae");
        assert_eq!(release.url, "https://releases.nixos.org/nix/nix-2.36.0/nix-2.36.0-aarch64-linux.tar.xz");
    }

    #[test]
    fn nix_installer_without_this_architecture_is_refused() {
        assert!(read_nix_installer(SAMPLE_NIX_INSTALLER, "riscv64").is_err());
    }

    #[test]
    fn nix_installer_laid_out_otherwise_is_refused() {
        let without_hash = SAMPLE_NIX_INSTALLER.replace("hash=ee69", "sum=ee69");
        assert!(read_nix_installer(&without_hash, "aarch64").is_err());
        let path_of_another_version =
            SAMPLE_NIX_INSTALLER.replace("r76nb4cwm5hsycf9dq8kcv63svbcxbfn/nix-2.36.0", "x/nix-2.37.0");
        assert!(read_nix_installer(&path_of_another_version, "aarch64").is_err());
        let version_that_is_not_one = SAMPLE_NIX_INSTALLER.replace("nix/nix-2.36.0/", "nix/nix-2.36.0;x/");
        assert!(read_nix_installer(&version_that_is_not_one, "aarch64").is_err());
    }

    /// The lines Homebrew's uninstaller ends with on bunix, where the
    /// person cannot remove /opt/homebrew itself and there is no sudo.
    const UNINSTALLER_END: &[&str] = &[
        "==> Removing empty directories...",
        "==> rmdir /opt/homebrew",
        "rmdir: failed to remove '/opt/homebrew': Permission denied",
        "Warning: Failed during: rmdir /opt/homebrew",
        "Warning: Homebrew partially uninstalled (but there were steps that failed)!",
        "To finish uninstalling rerun this script with `sudo`.",
        "/tmp/uninstall.sh: line 57: /usr/bin/sudo: No such file or directory",
    ];

    fn shown(lines: &[&str]) -> (Vec<String>, bool) {
        let mut shown = Vec::new();
        let lines = lines.iter().map(|line| line.to_string());
        let another_step_failed = show_uninstaller_output(lines, &mut |line| shown.push(line.to_string()));
        (shown, another_step_failed)
    }

    #[test]
    fn uninstaller_failing_only_at_the_prefix_says_nothing_of_it() {
        let (shown, another_step_failed) = shown(UNINSTALLER_END);
        assert_eq!(shown, vec!["==> Removing empty directories..."]);
        assert!(!another_step_failed);
    }

    #[test]
    fn uninstaller_failing_elsewhere_says_so() {
        let mut lines = vec!["Warning: Failed to delete /opt/homebrew/Cellar"];
        lines.extend_from_slice(UNINSTALLER_END);
        let (shown, another_step_failed) = shown(&lines);
        assert!(another_step_failed);
        assert!(shown.contains(&"Warning: Failed to delete /opt/homebrew/Cellar".to_string()));
        assert!(shown.iter().any(|line| line.contains("partially uninstalled")));
        assert!(!shown.iter().any(|line| line.contains("/usr/bin/sudo") || line.contains("with `sudo`")));
    }

    /// An empty directory of its own, standing for /, for one test
    fn new_root(name: &str) -> PathBuf {
        let root = std::env::temp_dir().join(format!("bunix-tools-test-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(&root).unwrap();
        root
    }

    fn put(root: &Path, path: &str, text: &str) {
        let file = under(root, path);
        std::fs::create_dir_all(file.parent().unwrap()).unwrap();
        std::fs::write(file, text).unwrap();
    }

    fn read(root: &Path, path: &str) -> String {
        std::fs::read_to_string(under(root, path)).unwrap()
    }

    const CHANGED_NIX_CONF: &str = "max-jobs = 8\n";

    #[test]
    fn etc_file_states_are_told_apart() {
        let root = new_root("states");
        assert!(matches!(etc_file_state(&root, &NIX_CONF), EtcFileState::Missing));

        put(&root, NIX_CONF.path, NIX_CONF.text);
        assert!(matches!(etc_file_state(&root, &NIX_CONF), EtcFileState::BunixCopy));

        put(&root, NIX_CONF.path, NIX_CONF.earlier[0]);
        assert!(matches!(etc_file_state(&root, &NIX_CONF), EtcFileState::EarlierBunixCopy));

        put(&root, NIX_CONF.path, CHANGED_NIX_CONF);
        assert!(matches!(etc_file_state(&root, &NIX_CONF), EtcFileState::Changed));
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn etc_files_take_the_place_of_missing_ones_only() {
        let root = new_root("write");
        put(&root, NIX_CONF.path, CHANGED_NIX_CONF);
        put(&root, NIX_SERVICE.path, "[Service]\nExecStart=/somewhere/else\n");

        let wrote_any = write_etc_files(&root, &NIX_ETC_FILES).unwrap();
        assert!(wrote_any);
        assert_eq!(read(&root, NIX_CONF.path), CHANGED_NIX_CONF);
        assert_eq!(read(&root, NIX_SOCKET.path), NIX_SOCKET.text);
        assert_eq!(read(&root, NIX_SERVICE.path), "[Service]\nExecStart=/somewhere/else\n");

        let wrote_again = write_etc_files(&root, &NIX_ETC_FILES).unwrap();
        assert!(!wrote_again);
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn builder_conf_names_the_store_only_once_written() {
        let store = nix_store().display().to_string();
        assert!(!NIX_BUILDER_CONF_TEXT.contains(&store));
        let text = nix_builder_conf().text;
        assert!(text.contains(&format!("sandbox-paths = /bin/sh={store}/{SEED_SH}?\n")));
        assert!(text.contains(&format!("build-dir = {NIX_BUILDS}\n")));
        assert!(!text.contains('@'));
    }

    #[test]
    fn an_earlier_bunix_copy_gives_way_and_reads_the_builder_settings() {
        let root = new_root("earlier");
        put(&root, NIX_CONF.path, NIX_CONF.earlier[0]);
        assert!(!nix_conf_reads_builder_conf(&root));

        write_etc_files(&root, &NIX_ETC_FILES).unwrap();
        assert_eq!(read(&root, NIX_CONF.path), NIX_CONF.text);
        assert!(nix_conf_reads_builder_conf(&root));

        // a person's own line, spelled another way, counts
        put(&root, NIX_CONF.path, "max-jobs = 8\ninclude /etc/nix/bunix-builder.conf\n");
        assert!(nix_conf_reads_builder_conf(&root));
        put(&root, NIX_CONF.path, "max-jobs = 8\n# !include bunix-builder.conf\n");
        assert!(!nix_conf_reads_builder_conf(&root));
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn only_bunix_own_units_count_as_nix_installed() {
        let root = new_root("units");
        assert!(!has_bunix_units(&root));

        put(&root, NIX_SERVICE.path, "[Service]\nExecStart=/somewhere/else\n");
        assert!(!has_bunix_units(&root));

        put(&root, NIX_SOCKET.path, NIX_SOCKET.text);
        assert!(has_bunix_units(&root));
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn uninstaller_failing_at_a_formula_named_for_sudo_says_so() {
        let mut lines = vec!["Warning: Failed to delete /opt/homebrew/Cellar/sudo-rs"];
        lines.extend_from_slice(UNINSTALLER_END);
        let (shown, another_step_failed) = shown(&lines);
        assert!(another_step_failed);
        assert!(shown.contains(&"Warning: Failed to delete /opt/homebrew/Cellar/sudo-rs".to_string()));
    }
}
