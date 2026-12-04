# Homebrew (`bunix tools add homebrew`) for the person whose it is: its
# programs on PATH, and the completions of brew and of what it installs.
# Here, in the system, and not in a person's files: it needs nothing of
# their dotfiles, and does nothing once Homebrew is removed.
#
# Only for that person.  /opt/homebrew is theirs: what is in it runs as
# whoever finds it on PATH, and a completion file is fish code, run by
# whoever completes the command it is named for.  Another user, root
# above all, would run what that person put there.
set -l homebrew /opt/homebrew
if not test -O $homebrew
    exit
end

# brew and what it installs: after what a person built here
# (/usr/local/bin), and before the system's own: what a person installs
# is what they mean by its name.
set -l homebrew_paths
for directory in $homebrew/bin $homebrew/sbin
    if test -d $directory; and not contains -- $directory $PATH
        set -a homebrew_paths $directory
    end
end
if set -q homebrew_paths[1]
    set -l with_homebrew
    for directory in $PATH
        set -a with_homebrew $directory
        if test "$directory" = /usr/local/bin
            set -a with_homebrew $homebrew_paths
        end
    end
    # a PATH without /usr/local/bin: first, then
    if not contains -- $homebrew_paths[1] $with_homebrew
        set -p with_homebrew $homebrew_paths
    end
    set -gx PATH $with_homebrew
end

# The completions: brew links them into the directory below, which fish
# does not look in, as `brew shellenv fish` sets only PATH.  Right after
# a person's own completions, so that theirs still win, and Homebrew's
# win over those fish makes of man pages.
set -l homebrew_completions $homebrew/share/fish/vendor_completions.d
if not test -d $homebrew_completions
    exit
end
if contains -- $homebrew_completions $fish_complete_path
    exit
end

set -l own_completions $__fish_config_dir/completions
set -l with_homebrew
for directory in $fish_complete_path
    set -a with_homebrew $directory
    if test "$directory" = "$own_completions"
        set -a with_homebrew $homebrew_completions
    end
end
# a path without the person's own directory: first, then
if not contains -- $homebrew_completions $with_homebrew
    set -p with_homebrew $homebrew_completions
end
set fish_complete_path $with_homebrew
