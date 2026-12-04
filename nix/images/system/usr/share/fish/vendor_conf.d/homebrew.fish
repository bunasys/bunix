# Completions of Homebrew and of what it installs (`bunix tools add
# homebrew`): brew links them into the directory below, which fish does
# not look in, as `brew shellenv fish` sets only PATH.  Right after a
# person's own completions, so that theirs still win, and Homebrew's win
# over those fish makes of man pages.  Here, in the system, and not in a
# person's files: it works for every user, needs nothing of their
# dotfiles, and does nothing once Homebrew is removed.
set -l homebrew_completions /opt/homebrew/share/fish/vendor_completions.d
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
