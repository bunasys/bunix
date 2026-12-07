//! bunix: what a person runs to look after their bunix system.
//!
//! It does nothing of its own to the system: updates are systemd-sysupdate's
//! and extensions systemd-sysext's, as docs/updates.md has them; tools are
//! their makers' (tools.rs).  What is here is the asking, in the order a
//! person would have to know, and the telling of what happens
//! (sysupdate.rs, screen.rs).

mod ext;
mod install;
mod screen;
mod sysupdate;
mod tools;
mod update;

use std::os::unix::process::CommandExt;
use std::process::{Command, ExitCode};

const USAGE: &str = "\
bunix: look after this bunix system

  bunix version             what this system is: its os-release
  bunix update              install the newest release
  bunix ext                 list the extensions, and which are on
  bunix ext enable <name>...
                            turn them on: download each, and lay it over /usr
                            (it comes with the newest release, if this is not it)
  bunix install             list the packages that can be built here
  bunix install <name>      build one on this machine, and install it in /usr/local
                            (with the llvm extension)
  bunix tools               list the tools bunix can install (Homebrew, Nix), and which are on
  bunix tools add <name>... install them, with what they need
  bunix tools add nix --builder
                            Nix, set up to build bunix itself (docs/tools.md)
  bunix tools remove <name>...
                            remove them (--purge: their data too; --yes: ask nothing)
";

fn main() -> ExitCode {
    let arguments: Vec<String> = std::env::args().skip(1).collect();
    match run(&arguments) {
        Ok(()) => ExitCode::SUCCESS,
        Err(why) => {
            screen::failed(&why);
            ExitCode::FAILURE
        }
    }
}

fn run(arguments: &[String]) -> Result<(), String> {
    let words: Vec<&str> = arguments.iter().map(String::as_str).collect();
    match words.as_slice() {
        ["version"] | ["--version"] => version(),
        ["update"] => {
            become_root(arguments)?;
            update::update()
        }
        ["ext"] | ["ext", "list"] => ext::list(),
        ["ext", "enable", names @ ..] if !names.is_empty() => {
            // every name is checked before run0 asks for a password
            for name in names {
                ext::check_there_is(name)?;
                ext::refuse_on_tty1(name)?;
            }
            become_root(arguments)?;
            for name in names {
                ext::enable(name)?;
            }
            Ok(())
        }
        ["install"] => install::list(),
        ["install", name] => {
            install::check_there_is(name)?;
            become_root(arguments)?;
            install::install(name)
        }
        // As the person who typed it, not as root: each step that needs
        // root asks through run0 on its own (tools.rs).
        ["tools"] | ["tools", "list"] => tools::list(),
        ["tools", "add", names @ ..] => tools::add(names),
        ["tools", "remove", words @ ..] => tools::remove(words),
        ["tools", "as-root", words @ ..] => tools::as_root(words),
        [] | ["help"] | ["--help"] | ["-h"] => {
            screen::say(USAGE.trim_end());
            Ok(())
        }
        _ => Err(format!("That is no command of bunix's.\n{USAGE}")),
    }
}

/// The system's os-release as it is, by its own rule: /etc's, else
/// /usr/lib's.  It names this release (IMAGE_VERSION) and its build.
fn version() -> Result<(), String> {
    let text = std::fs::read_to_string("/etc/os-release")
        .or_else(|_| std::fs::read_to_string("/usr/lib/os-release"))
        .map_err(|error| format!("Cannot read os-release: {error}."))?;
    screen::say(text.trim_end());
    Ok(())
}

/// Comes back only as root.  For a person who is not, this program is
/// started again in its own place by run0, which asks them for their
/// password (polkit: a member of wheel).
fn become_root(arguments: &[String]) -> Result<(), String> {
    if runs_as_root() {
        return Ok(());
    }
    let this_program =
        std::env::current_exe().map_err(|error| format!("Cannot find this program's own file: {error}."))?;
    let mut run0 = Command::new("run0");
    // run0 starts a program with an environment of its own; a person's
    // wish for no colour is to go with it
    if std::env::var_os("NO_COLOR").is_some() {
        run0.arg("--setenv=NO_COLOR");
    }
    let not_started = run0.arg(this_program).args(arguments).exec();
    Err(format!("This changes the system, and run0 could not be started to ask for that: {not_started}."))
}

/// The standard library has no getuid: the kernel says who a process runs
/// as in /proc/self/status, "Uid:" and four numbers, the second the one
/// its rights are judged by.
fn runs_as_root() -> bool {
    let Ok(status) = std::fs::read_to_string("/proc/self/status") else {
        return false;
    };
    let effective_user = status
        .lines()
        .find_map(|line| line.strip_prefix("Uid:"))
        .and_then(|numbers| numbers.split_whitespace().nth(1));
    effective_user == Some("0")
}
