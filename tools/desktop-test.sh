#!/bin/sh
# Tests the desktop extension (nix/images/desktop.nix) on a test system
# in a virtual machine, from an Apple Silicon Mac:
#
#   tools/desktop-test.sh
#
# The machine is a test system's disk, as tools/boot-vm.sh starts one,
# with a screen, a keyboard and a sound card.  Then:
#
#   1. the extension, signed with the development key, is put where an
#      update puts it, and systemd-sysext merges it; the unit it brings
#      (the font cache) runs, the generic font names are the fonts bunix
#      means, in English and Arabic, and libinput's udev rules reach the
#      keyboard, which was there before them; upower answers; and
#      xdg-open opens a link in the application set for its scheme
#   2. the login screen comes up: greetd, upheld once merged, runs DMS's
#      greeter on tty1, in niri, which draws with OpenGL through Mesa's
#      llvmpipe; libinput finds the keyboard; niri takes a picture of the
#      screen, copied here to be looked at
#   3. a person logs in, typing their name and password on the machine's
#      keyboard: their session is niri with DMS, and a session bus; their
#      keyring, which the password unlocked, keeps a secret, hands an
#      application one through the desktop portal, and its
#      file takes a new password; a picture of the desktop is copied
#      here too; and Qt has a UTF-8 locale (base.nix, c-utf8-locale)
#   4. sound: the card's volumes are set, WirePlumber gives the person's
#      PipeWire the card for its output, and a sound plays through it
#   5. the terminal, FUSE and Flatpak: Alacritty opens a window in the
#      person's session, pictured too; the person mounts a FUSE file
#      system (libfuse's example) through fusermount3, and reads a file
#      in it, once with libfuse 3 and once with libfuse 2, as AppImages
#      do; Flathub is Flatpak's remote for the system installation, the
#      system bus starts Flatpak's system helper, bubblewrap makes a
#      sandbox for the person, and the desktop portal answers on their
#      session bus, with GTK's backend: a link opened through it reaches
#      the browser their mimeapps.list names (the test's own)
#   6. another console: Ctrl+Alt+F2, pressed on the keyboard while the
#      person's desktop has tty1, shows a login prompt on tty2, and the
#      person logs in there; Ctrl+Alt+F1 brings their desktop back
#
# What is not tested: a GPU's own driver.  The x86_64 machine's GPU is
# QEMU's standard VGA, and the arm64 one's virtio's, 2D only (QEMU on a
# Mac): Mesa draws with llvmpipe on both, which niri is told to take.
# Nor a Mac's sound card: the arm64 machine's is virtio's, the x86_64
# one's QEMU's Intel HD Audio, and what they play goes nowhere.
# Nor what a person sees: the pictures are the screen as niri drew it,
# which only a look at them says is right.  Nor the greeter's picker of
# people, which only a click opens: the test has it ask for a name.
#
#   BUNIX_ARCHITECTURE, BUNIX_X86_BUILDER
#                      tools/test-machine.sh
#   BUNIX_SSH_KEY      the public key the test logs in with; default
#                      ~/.ssh/id_mldsa44_ed25519.pub
#   BUNIX_SSH_PORT     the port for the machine's SSH; default 2022
#
# Needs: what tools/boot-vm.sh needs, and python3 where QEMU runs (this
# Mac, or the x86_64 builder): it types on the machine's keyboard.
set -eu

public_key_file=${BUNIX_SSH_KEY:-$HOME/.ssh/id_mldsa44_ed25519.pub}
if [ ! -f "$public_key_file" ]; then
    echo "desktop-test.sh: no public key in $public_key_file to log in with" >&2
    exit 1
fi
ssh_port=${BUNIX_SSH_PORT:-2022}
# A machine that is not this test's, on the port, would answer for it.
if nc -z 127.0.0.1 "$ssh_port" 2> /dev/null; then
    echo "desktop-test.sh: port $ssh_port is taken; end what has it, or set BUNIX_SSH_PORT" >&2
    exit 1
fi
tool=desktop-test.sh
. "$(dirname "$0")/test-machine.sh"

fail() {
    echo "desktop-test.sh: FAILED: $*" >&2
    echo "the machine's console is in $work/console.log" >&2
    exit 1
}
prepare_machine
version=$(release_version)

echo "building a test system's disk, and its desktop extension"
disk=$(build "$source/nix/images/disk.nix" --argstr espSize 512M \
    --argstr usrSlotSize 512M --argstr usrVeritySize 8M)
desktop=$(build "$source/nix/images/desktop.nix" -A image)
# the FUSE file systems step 5 mounts, which no image has
fuse_hello=$(build "$source/nix/desktop.nix" -A fuse-hello)
copy_built_file_to_machine "$disk/disk.raw" disk.raw
in_machine_directory "truncate -s +2G disk.raw"
copy_built_file "$desktop/desktop_*.raw" "$work/desktop.raw"
copy_built_file "$fuse_hello/usr/bin/fuse-hello" "$work/fuse-hello"
copy_built_file "$fuse_hello/usr/bin/fuse2-hello" "$work/fuse2-hello"

# The key that may log in, as boot-vm.sh gives it: a credential on the
# kernel's command line, which the firmware hands over (SMBIOS).
key_word="systemd.set_credential_binary=bunix.authorized_keys:$(base64 < "$public_key_file" | tr -d '\n')"
smbios_words=$(printf 'console=%s %s' "$console" "$key_word" | sed 's/,/,,/g')
# BUNIX_MONITOR: the keyboard of step 3 is typed on through QEMU's monitor
export BUNIX_MONITOR=1
# A sound card whose sound goes nowhere (an audio backend of "none"): on
# arm64 virtio's, which the kernel has built in, on x86_64 Intel HD
# Audio, whose modules the kernel has (boot/linux/)
case $architecture in
aarch64) sound_card="-device virtio-sound-pci,audiodev=silence" ;;
x86_64) sound_card="-device intel-hda -device hda-duplex,audiodev=silence" ;;
*) fail "no sound card for a machine of $architecture" ;;
esac
# shellcheck disable=SC2086
start_qemu $machine_on_real_processor $efi_firmware -audiodev none,id=silence $sound_card \
    -drive "file=$machine_directory/disk.raw,format=raw,if=virtio" \
    -smbios "type=11,value=io.systemd.stub.kernel-cmdline-extra=$smbios_words"
trap 'kill $qemu 2> /dev/null || true' EXIT

in_guest() {
    ssh -p "$ssh_port" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
        -o ConnectTimeout=3 -o LogLevel=ERROR root@127.0.0.1 "$@"
}
deadline=$(($(date +%s) + 120))
until in_guest true 2> /dev/null; do
    if [ "$(date +%s)" -ge "$deadline" ] || ! kill -0 "$qemu" 2> /dev/null; then
        fail "the machine did not answer on SSH"
    fi
    sleep 2
done
# Only to wait until the machine has started: how it started is
# boot-vm.sh's to check, and what is tested here is what comes after.
in_guest systemctl is-system-running --wait > /dev/null 2>&1 || true

echo "1. the desktop extension is merged"
# where an update puts a version's extensions (sysupdate.d/), read-only
# as it leaves them
extension=/var/lib/bunix/extensions/desktop_$version.raw
in_guest "mkdir -p /var/lib/bunix/extensions && cat > $extension && chmod 0444 $extension" \
    < "$work/desktop.raw" || fail "could not put the extension on the machine"
in_guest "systemctl restart systemd-sysext.service" \
    || fail "systemd-sysext did not merge the extensions; see: journalctl -u systemd-sysext"
in_guest "systemd-sysext status" > "$work/sysext.log" 2>&1 || true
grep -q desktop "$work/sysext.log" || fail "the desktop extension is not merged; see $work/sysext.log"
in_guest "command -v niri" > /dev/null || fail "merged, but niri is not there"
# Upheld by multi-user.target, which systemd starts as soon as it knows
# the unit: after the merge, which has it read its units again.  The
# unit is active even when fc-cache fails (`-`: an upheld unit that
# fails is started again and again), so fc-cache's own status is asked.
in_guest "timeout 60 sh -c 'until systemctl is-active -q fontconfig-cache.service; do sleep 1; done'" \
    || fail "the font cache's unit did not start"
fc_cache_status=$(in_guest "systemctl show --property=ExecMainStatus --value fontconfig-cache.service")
[ "$fc_cache_status" = 0 ] || fail "fc-cache failed (status $fc_cache_status); see: journalctl -u fontconfig-cache"
# The fonts the generic names are (files/fontconfig/58-bunix-fonts.conf),
# as every program's Fontconfig finds them: for text in no language, in
# Arabic (lang=ar), and for an Arabic letter (alef, U+0627) in a page
# whose font has none.
expect_font() {
    found=$(in_guest "fc-match -f '%{family[0]}' '$1'") || fail "fc-match could not match $1"
    [ "$found" = "$2" ] || fail "$1 is $found, and was to be $2"
}
expect_font sans-serif "Noto Sans"
expect_font serif "Noto Serif"
expect_font monospace "Noto Sans Mono"
expect_font emoji "Noto Color Emoji"
expect_font sans-serif:lang=ar "Noto Sans Arabic"
expect_font serif:lang=ar "Noto Naskh Arabic"
expect_font sans-serif:charset=627 "Noto Sans Arabic"
expect_font serif:charset=627 "Noto Naskh Arabic"
expect_font monospace:lang=ar "Kawkab Mono"
expect_font monospace:charset=627 "Kawkab Mono"
# Symbols no other font has, which terminals drew as boxes: ⎿ and ⏵
expect_font monospace:charset=23bf "Noto Sans Symbols"
expect_font monospace:charset=23f5 "Noto Sans Symbols 2"
# The keyboard was there before libinput's rules: what the merge does to
# udev (systemd-sysext.service.d/bunix.conf) gives it what they set.
in_guest "udevadm settle && udevadm info --query=property /dev/input/event*" > "$work/input.log" 2>&1 || true
grep -q "^LIBINPUT_DEVICE_GROUP=" "$work/input.log" \
    || fail "libinput's udev rules did not reach the input devices; see $work/input.log"
echo "  merged; niri is there, the font cache was made with the Noto and Arabic fonts, and libinput's rules reached the keyboard"
# upower, upheld once merged, answers on the system bus, with its
# settings, which are in /usr (desktop/upower.sh).  No battery: neither
# machine has one, and what it says of a Mac's is not tested.
if ! in_guest "timeout 60 sh -c 'until systemctl is-active -q upower.service; do sleep 1; done'"; then
    in_guest "systemctl status --no-pager upower.service; journalctl -b --no-pager -u upower.service" > "$work/upower.log" 2>&1 || true
    fail "upower did not start; see $work/upower.log"
fi
in_guest "upower --dump" > "$work/upower.log" 2>&1 || fail "upower does not answer; see $work/upower.log"
grep -q "critical-action: *PowerOff" "$work/upower.log" \
    || fail "upower would not power off at an empty battery; see $work/upower.log"
in_guest "journalctl -b --no-pager -u upower.service" > "$work/upower-journal.log" 2>&1 || true
if grep -q "failed to load config file" "$work/upower-journal.log"; then
    fail "upower did not find its settings; see $work/upower-journal.log"
fi
echo "  upower answers, with its settings"
# xdg-open, the generic way it takes on niri (desktop/xdg-utils.sh): a
# link goes to the application its scheme's default names, found by
# xdg-mime in a home's mimeapps.list and applications/; and xdg-mime
# tells a local file's type with `file`.  The application is the test's:
# it writes down the link it was given.  xdg-open asks xdg-mime only when
# there is a display, and looks for none but the variable's being set.
in_guest "sh -s" > "$work/xdg-open.log" 2>&1 <<'EOF' || fail "could not set up xdg-open's test; see $work/xdg-open.log"
set -e
home=/tmp/xdg-test
mkdir -p $home/.config $home/.local/share/applications
printf '#!/bin/sh\necho "$1" > %s/opened\n' $home > $home/handler
chmod 755 $home/handler
printf '[Desktop Entry]\nType=Application\nName=bunix test\nExec=%s/handler %%u\n' $home \
    > $home/.local/share/applications/bunix-test.desktop
printf '[Default Applications]\nx-scheme-handler/bunix-test=bunix-test.desktop\n' > $home/.config/mimeapps.list
echo hello > $home/note.txt
EOF
xdg_test_env="env HOME=/tmp/xdg-test XDG_CONFIG_HOME=/tmp/xdg-test/.config XDG_DATA_HOME=/tmp/xdg-test/.local/share WAYLAND_DISPLAY=wayland-test"
in_guest "$xdg_test_env xdg-open bunix-test://hello && cat /tmp/xdg-test/opened" >> "$work/xdg-open.log" 2>&1 \
    || fail "xdg-open did not open a link; see $work/xdg-open.log"
grep -q '^bunix-test://hello$' "$work/xdg-open.log" \
    || fail "xdg-open gave the link's application something else; see $work/xdg-open.log"
xdg_filetype=$(in_guest "$xdg_test_env xdg-mime query filetype /tmp/xdg-test/note.txt") \
    || fail "xdg-mime could not tell a file's type"
[ "$xdg_filetype" = text/plain ] || fail "xdg-mime says a text file is $xdg_filetype"
echo "  xdg-open opens a link in the application its scheme's default names, and xdg-mime tells a file's type"

echo "2. the login screen comes up"
# The services the login screen needs, upheld once merged: the list of
# people (accountsservice) and greetd, which runs the greeter on tty1
for unit in accounts-daemon.service greetd.service; do
    if ! in_guest "timeout 60 sh -c 'until systemctl is-active -q $unit; do sleep 1; done'"; then
        in_guest "systemctl status --no-pager $unit; journalctl -b --no-pager -u $unit" > "$work/$unit.log" 2>&1 || true
        fail "$unit did not start; see $work/$unit.log"
    fi
done
# A person to log in as, and greetd started again with the test's own
# configuration: the extension's (/usr/share/greetd), with three
# variables more for the greeter's command:
#   BUNIX_NIRI_SOFTWARE_RENDERING=1   niri draws with llvmpipe (as the
#                                     person's own niri, through their
#                                     systemd's environment)
#   RUST_LOG                          niri's renderer line in its log
#   DMS_GREET_REMEMBER_LAST_USER=false
#                                     the greeter asks for a name: one that
#                                     remembers shows a picker of people,
#                                     which only a click opens
in_guest "useradd --create-home sara && echo sara:secret | chpasswd" \
    || fail "could not make a person to log in as"
in_guest "mkdir -p /run/desktop-test /run/systemd/system/greetd.service.d /etc/systemd/user.conf.d
    sed 's|^command = \"|command = \"env BUNIX_NIRI_SOFTWARE_RENDERING=1 RUST_LOG=niri=info,smithay::backend::renderer::gles=info DMS_GREET_REMEMBER_LAST_USER=false |' \
        /usr/share/greetd/config.toml > /run/desktop-test/greetd.toml
    grep -q '^command = \"env BUNIX_NIRI_SOFTWARE_RENDERING=1 ' /run/desktop-test/greetd.toml
    printf '[Service]\nExecStart=\nExecStart=/usr/bin/greetd --config /run/desktop-test/greetd.toml\n' \
        > /run/systemd/system/greetd.service.d/desktop-test.conf
    printf '[Manager]\nDefaultEnvironment=BUNIX_NIRI_SOFTWARE_RENDERING=1\n' \
        > /etc/systemd/user.conf.d/desktop-test.conf
    systemctl daemon-reload && systemctl restart greetd.service" \
    || fail "could not start greetd again with the test's configuration (has /usr/share/greetd/config.toml a command line still?)"
# What greetd, the greeter and sara's session said: kept here, after a
# failure as after a pass
save_login_log() {
    in_guest "journalctl -b --no-pager -u greetd; journalctl -b --no-pager _UID=\$(id -u greeter); journalctl -b --no-pager _UID=\$(id -u sara); ls -l /dev/dri /dev/input; cat /sys/class/drm/*/status" \
        > "$work/login.log" 2>&1 || true
}
fail_with_login_log() {
    save_login_log
    fail "$* (greetd's, the greeter's and sara's log: $work/login.log)"
}
# The socket niri listens on (NIRI_SOCKET), once whom it runs as has it
# and the interface on it (Quickshell's qs, the greeter's or DMS's): in
# their runtime directory, the newest, should a niri before it have left
# one
wait_for_shell_of() {
    user=$1
    failure=$2
    socket=
    deadline=$(($(date +%s) + 90))
    until [ -n "$socket" ] && in_guest "pgrep -u $user -x 'qs|quickshell'" > /dev/null; do
        if [ "$(date +%s)" -ge "$deadline" ]; then
            fail_with_login_log "$failure"
        fi
        sleep 2
        socket=$(in_guest "ls -t /run/user/\$(id -u $user)/niri.*.sock 2> /dev/null | head -n 1" || true)
    done
    echo "$socket"
}
greeter_socket=$(wait_for_shell_of greeter "the login screen did not come up: no niri, or no Quickshell, as the greeter user") \
    || exit 1
in_guest "NIRI_SOCKET=$greeter_socket niri msg outputs" > "$work/outputs.log" 2>&1 \
    || fail_with_login_log "the greeter's niri does not answer; see $work/outputs.log"
grep -q "^Output" "$work/outputs.log" || fail_with_login_log "the greeter's niri has no screen"
sed -n 's/^Output /  screen: /p' "$work/outputs.log"
save_login_log
renderer=$(grep -o "GL Renderer: .*" "$work/login.log" | head -n 1 || true)
case $renderer in
    *llvmpipe*) echo "  $renderer" ;;
    *) fail "the greeter's niri did not draw with llvmpipe (${renderer:-no renderer in its log}); see $work/login.log" ;;
esac
# what libinput makes of the machine's input devices, as niri sees them
in_guest "libinput list-devices" > "$work/libinput.log" 2>&1 || true
grep -q "^Capabilities: *keyboard" "$work/libinput.log" \
    || fail_with_login_log "libinput finds no keyboard; see $work/libinput.log"
echo "  libinput finds the keyboard"

# A picture of a screen, as niri drew it: written where its user can
# write, and copied here
take_picture() {
    user=$1
    socket=$2
    copy=$3
    picture=/run/user/$(in_guest "id -u $user")/desktop-test.png
    in_guest "NIRI_SOCKET=$socket niri msg action screenshot-screen --path $picture" > /dev/null \
        || fail_with_login_log "niri did not take a picture of its screen"
    in_guest "timeout 10 sh -c 'until [ -s $picture ]; do sleep 1; done'; cat $picture" > "$copy" \
        || fail_with_login_log "niri wrote no picture of its screen"
    # a PNG file starts with these eight bytes
    [ "$(head -c 8 "$copy" | od -An -tx1 | tr -d ' \n')" = 89504e470d0a1a0a ] \
        || fail "what niri wrote is not a picture"
}
# Quickshell has started, and draws its first frame some seconds after:
# no sign of that reaches outside, so the test waits
qs_draws_its_first_frame=10
sleep $qs_draws_its_first_frame
take_picture greeter "$greeter_socket" "$work/login-screen.png"
echo "  the login screen: $work/login-screen.png"

echo "3. a person logs in, and DMS comes up"
# Typed on the machine's keyboard, through QEMU's monitor
# (test-machine.sh, BUNIX_MONITOR), which python3 talks to where QEMU
# runs: the name, then the password
cat > "$work/monitor.py" <<'PYTHON'
# Each line of the standard input to QEMU's monitor, a moment apart
import socket, sys, time
monitor = socket.socket(socket.AF_UNIX)
monitor.connect("monitor")
for line in sys.stdin:
    monitor.sendall(line.encode())
    time.sleep(0.15)
monitor.close()
PYTHON
send_to_machine monitor.py
type_on_keyboard() {
    keys=$(printf '%s' "$1" | fold -w 1 | sed 's/^/sendkey /')
    printf '%s\nsendkey ret\n' "$keys" | in_machine_directory "python3 monitor.py" \
        || fail "could not type on the machine's keyboard (is python3 where QEMU runs?)"
}
type_on_keyboard sara
# the greeter asks greetd about the name before it shows the password's
# field, which takes it a moment
greeter_shows_the_password_field=3
sleep $greeter_shows_the_password_field
type_on_keyboard secret
# The session greetd starts (niri-session, niri.service) as sara, and DMS
# in it (dms.service, wanted by niri.service)
sara_socket=$(wait_for_shell_of sara "sara's session did not come up: no niri, or no DMS's Quickshell") \
    || exit 1
in_guest "loginctl list-sessions --no-legend" > "$work/sessions.log" 2>&1 || true
grep -q " sara " "$work/sessions.log" || fail "sara has no logind session; see $work/sessions.log"
# the session bus, which the person's own services talk over
in_guest "test -S /run/user/\$(id -u sara)/bus" \
    || fail "sara's session has no session bus (dbus-user-session)"
echo "  sara is logged in, with DMS and a session bus"
# The keyring (docs/desktop.md, "The keyring"): sara's oo7-daemon, which
# pam_oo7 handed the password typed above, made their Login keyring with
# it, unlocked.  A secret stored is read back without a prompt, which
# only an unlocked keyring does: nothing on niri could answer one.
keyring_as_sara="runuser -u sara -- env XDG_RUNTIME_DIR=/run/user/\$(id -u sara) DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/\$(id -u sara)/bus"
if ! in_guest "timeout 30 sh -c 'until $keyring_as_sara systemctl --user is-active -q oo7-daemon.service; do sleep 1; done'"; then
    in_guest "$keyring_as_sara systemctl --user status --no-pager oo7-daemon.service; journalctl -b --no-pager -t pam_oo7 -t oo7-daemon -t oo7-daemon-login" \
        > "$work/keyring.log" 2>&1 || true
    fail "sara's keyring (oo7-daemon) did not start; see $work/keyring.log"
fi
in_guest "echo desktop-test-secret | $keyring_as_sara oo7-cli store 'desktop-test' test=desktop-test" \
    > "$work/keyring.log" 2>&1 || fail "could not store a secret in sara's keyring; see $work/keyring.log"
stored=$(in_guest "$keyring_as_sara timeout 10 oo7-cli lookup --secret-only test=desktop-test" 2>> "$work/keyring.log") \
    || fail "could not read back the secret from sara's keyring; see $work/keyring.log"
[ "$stored" = desktop-test-secret ] || fail "sara's keyring gave back '$stored', not the secret stored"
in_guest "test -f /home/sara/.local/share/keyrings/v1/login.keyring" \
    || fail "sara's keyring is not the Login keyring, made at login, in their home"
echo "  sara's keyring was unlocked by their login, and keeps a secret"
# A sandboxed application's way to the keyring (docs/flatpak.md,
# "Secret"): the desktop portal's Secret, which oo7's backend answers.
# Asked from outside a sandbox, as an application with no name and, as
# Chromium asks, with no options.  The secret is written to the file
# handed over (busctl's descriptor 3), after the call returns.  busctl
# has left the bus by then, and the portal drops a request whose caller
# has left: so it is asked again until one is answered first.  Asked for
# twice, it is the same secret, which only one kept in the keyring is.
# Here, while the keyring is unlocked.
in_guest "$keyring_as_sara sh -s" > "$work/secret-portal.log" 2>&1 <<'EOF' || secret_portal_failed=yes
retrieve_secret="busctl --user call org.freedesktop.portal.Desktop /org/freedesktop/portal/desktop org.freedesktop.portal.Secret RetrieveSecret ha{sv}"
for copy in first second; do
    deadline=$(($(date +%s) + 30))
    until [ -s ~/portal-secret-$copy ]; do
        [ "$(date +%s)" -lt "$deadline" ] || exit 1
        $retrieve_secret 3 0 3> ~/portal-secret-$copy || exit 1
        sleep 1
    done
done
cmp ~/portal-secret-first ~/portal-secret-second
EOF
if [ -n "${secret_portal_failed:-}" ]; then
    in_guest "journalctl -b --no-pager _UID=\$(id -u sara) | grep -i -E 'portal|oo7'" >> "$work/secret-portal.log" 2>&1 || true
    fail "the portal gave sara no secret from their keyring, or not the same one twice; see $work/secret-portal.log"
fi
echo "  the portal hands an application its secret, kept in sara's keyring"
# After a passwd, the keyring's own password is changed in its file, with
# its daemon started again with no password, which leaves it locked: the
# way docs/desktop.md gives, as niri has no prompt for oo7-cli's usual
# way.  Changed, read with the new one, and changed back.
login_keyring=/home/sara/.local/share/keyrings/v1/login.keyring
in_guest "$keyring_as_sara systemctl --user restart oo7-daemon.service" \
    >> "$work/keyring.log" 2>&1 || fail "could not start sara's oo7-daemon again; see $work/keyring.log"
in_guest "echo secret | $keyring_as_sara oo7-cli change-secret --keyring $login_keyring --secret - changed-secret" \
    >> "$work/keyring.log" 2>&1 || fail "could not change the password of sara's keyring file; see $work/keyring.log"
stored=$(in_guest "$keyring_as_sara oo7-cli lookup --keyring $login_keyring --secret changed-secret --secret-only test=desktop-test" 2>> "$work/keyring.log") \
    || fail "could not read sara's keyring file with its new password; see $work/keyring.log"
[ "$stored" = desktop-test-secret ] || fail "sara's keyring file, with its new password, gave back '$stored'"
in_guest "echo changed-secret | $keyring_as_sara oo7-cli change-secret --keyring $login_keyring --secret - secret" \
    >> "$work/keyring.log" 2>&1 || fail "could not change the password of sara's keyring file back; see $work/keyring.log"
echo "  sara's keyring file takes a new password, with no prompt"
sleep $qs_draws_its_first_frame
take_picture sara "$sara_socket" "$work/desktop.png"
echo "  the desktop: $work/desktop.png"
# Qt says so when the locale it is given (systemd's C.UTF-8) is not on
# the system, and falls back to ASCII
save_login_log
if grep -q "Detected locale" "$work/login.log"; then
    # what DMS's Quickshell was given, and what glibc makes of it
    locale_of_dms="tr '\0' '\n' < /proc/\$(pgrep -u sara -x 'qs|quickshell' | head -n 1)/environ | grep -E '^(LANG|LC_)'"
    in_guest "$locale_of_dms; locale charmap" > "$work/locale.log" 2>&1 || true
    fail "Qt found no UTF-8 locale; see $work/login.log, and its locale: $work/locale.log"
fi
echo "  Qt has the C.UTF-8 locale"

echo "4. sound"
in_guest "systemctl is-active -q alsa-restore.service && amixer -c 0 scontrols" > "$work/sound.log" 2>&1 \
    || fail "the sound card's volumes were not set (alsa-restore.service); see $work/sound.log"
echo "  the card's volumes are set"
# ALSA's profiles of sound cards, which WirePlumber reads, and on arm64
# those of Apple's cards (docs/mac-speakers.md).  No Apple card here: the
# check below that WirePlumber still gives the card PipeWire's output is
# the test that matters.  On x86_64 alsa-lib is asked for the card's
# profile: upstream's for Intel HD Audio says it has none for this model,
# which only a profile alsa-lib found and read can say.
if [ "$architecture" = x86_64 ]; then
    in_guest "alsaucm -c hw:0 list _verbs" > "$work/ucm.log" 2>&1 || true
    grep -q "UCM is not supported for this HDA model" "$work/ucm.log" \
        || fail "alsa-lib did not read ALSA's profiles of sound cards; see $work/ucm.log"
fi
if [ "$architecture" = aarch64 ]; then
    in_guest "test -d /usr/share/alsa/ucm2/conf.d/macaudio" \
        || fail "no profiles of a Mac's sound card (ucm2/conf.d/macaudio) in arm64's desktop extension"
fi
echo "  ALSA's profiles of sound cards are there"
# A Mac's speakers' protection (docs/mac-speakers.md): on arm64, there,
# known to systemd, its udev rules sound, and not running, since this
# machine is no Mac (its udev rule starts it only for a Mac's speakers)
if [ "$architecture" = aarch64 ]; then
    in_guest "speakersafetyd --help" > "$work/speakersafetyd.log" 2>&1 \
        || fail "speakersafetyd does not run; see $work/speakersafetyd.log"
    in_guest "udevadm verify /usr/lib/udev/rules.d/95-speakersafetyd.rules /usr/lib/udev/rules.d/96-speakersafetyd-aurora.rules" \
        >> "$work/speakersafetyd.log" 2>&1 \
        || fail "udev does not take speakersafetyd's rules; see $work/speakersafetyd.log"
    in_guest "systemctl show -p LoadState -p ActiveState speakersafetyd.service" > "$work/speakersafetyd-unit.log" 2>&1 || true
    grep -q '^LoadState=loaded$' "$work/speakersafetyd-unit.log" \
        || fail "systemd does not know speakersafetyd.service; see $work/speakersafetyd-unit.log"
    grep -q '^ActiveState=inactive$' "$work/speakersafetyd-unit.log" \
        || fail "speakersafetyd runs on a machine that is no Mac; see $work/speakersafetyd-unit.log"
    echo "  speakersafetyd is there, and does not run on a machine that is no Mac"
fi
# A MacBook Pro's Touch Bar keys (docs/mac-touch-bar.md): on arm64, there,
# known to systemd, its udev rules sound, and not running, since this
# machine has no Touch Bar.  Not started to see that it runs: it has no
# --help, and would look for the bar.
if [ "$architecture" = aarch64 ]; then
    in_guest "test -x /usr/bin/tiny-dfr && test -f /usr/share/tiny-dfr/config.toml" \
        || fail "tiny-dfr or its settings are not in arm64's desktop extension"
    in_guest "udevadm verify /usr/lib/udev/rules.d/99-touchbar-seat.rules /usr/lib/udev/rules.d/99-touchbar-tiny-dfr.rules" \
        > "$work/tiny-dfr.log" 2>&1 \
        || fail "udev does not take tiny-dfr's rules; see $work/tiny-dfr.log"
    in_guest "systemctl show -p LoadState -p ActiveState tiny-dfr.service" > "$work/tiny-dfr-unit.log" 2>&1 || true
    grep -q '^LoadState=loaded$' "$work/tiny-dfr-unit.log" \
        || fail "systemd does not know tiny-dfr.service; see $work/tiny-dfr-unit.log"
    grep -q '^ActiveState=inactive$' "$work/tiny-dfr-unit.log" \
        || fail "tiny-dfr runs on a machine with no Touch Bar; see $work/tiny-dfr-unit.log"
    echo "  tiny-dfr is there, and does not run on a machine with no Touch Bar"
fi
# As sara, in their session: their PipeWire, which WirePlumber gives the card
# a moment after both start; and a sound, through ALSA's default device,
# which is PipeWire.  Their session bus named too: root's ssh session has
# root's in DBUS_SESSION_BUS_ADDRESS (pam_systemd), which runuser keeps,
# and which sara may not connect to.
as_sara="runuser -u sara -- env XDG_RUNTIME_DIR=/run/user/\$(id -u sara) DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/\$(id -u sara)/bus"
in_guest "timeout 30 sh -c 'until $as_sara wpctl inspect @DEFAULT_AUDIO_SINK@; do sleep 1; done'" \
    >> "$work/sound.log" 2>&1 \
    || fail_with_login_log "WirePlumber gave PipeWire no output; see $work/sound.log"
# the card's, and not one PipeWire would make of nothing
grep -q 'node.name = "alsa_output\.' "$work/sound.log" \
    || fail "PipeWire's output is not the sound card; see $work/sound.log"
echo "  PipeWire has the card for its output"
in_guest "$as_sara aplay /usr/share/sounds/alsa/Front_Center.wav" >> "$work/sound.log" 2>&1 \
    || fail_with_login_log "no sound played through PipeWire; see $work/sound.log"
echo "  a sound played through PipeWire"
# The plugins a Mac's speakers are tuned with (docs/mac-speakers.md), in
# filter chains as asahi-audio has them: an LV2 plugin of lsp-plugins',
# bankstown and triforce, and PipeWire's convolver, which reads a WAV
# file.  One chain each, in one PipeWire of sara's (filter-chain.conf,
# which reads sara's filter-chain.conf.d).  A chain whose plugin lilv
# cannot find is no node; the plugins themselves are loaded, and the
# file read, only once sound goes through the chain, and a failure
# then is the chain's state, not its absence.  Each name here is a
# chain's node, in the configuration below, or in asahi-audio's graph for
# the J293.
filter_chains="bunix-test-lsp bunix-test-bankstown bunix-test-triforce bunix-test-convolver"
in_guest "$as_sara sh -c 'mkdir -p ~/.config/pipewire/filter-chain.conf.d && cat > ~/.config/pipewire/filter-chain.conf.d/bunix-test.conf'" <<'CHAINS'
context.modules = [
    { name = libpipewire-module-filter-chain args = {
        node.description = "bunix test: lsp-plugins"
        filter.graph = { nodes = [ { type = lv2 name = limiter plugin = "http://lsp-plug.in/plugins/lv2/limiter_stereo" } ] }
        capture.props = { node.name = "bunix-test-lsp" media.class = Audio/Sink }
        playback.props = { node.name = "bunix-test-lsp-out" node.passive = true } } }
    { name = libpipewire-module-filter-chain args = {
        node.description = "bunix test: bankstown"
        filter.graph = { nodes = [ { type = lv2 name = bass plugin = "https://chadmed.au/bankstown" } ] }
        capture.props = { node.name = "bunix-test-bankstown" media.class = Audio/Sink }
        playback.props = { node.name = "bunix-test-bankstown-out" node.passive = true } } }
    { name = libpipewire-module-filter-chain args = {
        node.description = "bunix test: triforce"
        filter.graph = { nodes = [ { type = lv2 name = beam plugin = "https://chadmed.au/triforce" } ] }
        capture.props = { node.name = "bunix-test-triforce" media.class = Audio/Sink }
        playback.props = { node.name = "bunix-test-triforce-out" node.passive = true } } }
    { name = libpipewire-module-filter-chain args = {
        node.description = "bunix test: convolver"
        filter.graph = { nodes = [ { type = builtin name = fir label = convolver
            config = { filename = "/usr/share/sounds/alsa/Front_Center.wav" } } ] }
        capture.props = { node.name = "bunix-test-convolver" media.class = Audio/Sink }
        playback.props = { node.name = "bunix-test-convolver-out" node.passive = true } } }
]
CHAINS
# On arm64, the J293's speakers' chain too, as asahi-audio has it but for
# where it plays: to the test machine's card, not to a Mac's speakers,
# which it would wait for (target.object, node.dont-fallback)
if [ "$architecture" = aarch64 ]; then
    in_guest "$as_sara sh -s" <<'J293' || fail "could not write the J293's filter chain for sara"
graph=/usr/share/asahi-audio/j293/graph.json
conf=~/.config/pipewire/filter-chain.conf.d/bunix-test-j293.conf
{
    echo 'context.modules = [ { name = libpipewire-module-filter-chain args ='
    grep -v -E 'target.object|node.dont-fallback' "$graph"
    echo '} ]'
} > "$conf"
J293
    filter_chains="$filter_chains audio_effect.j293-convolver"
    j293_report="  and through asahi-audio's chain for a J293's speakers"
fi
in_guest "setsid -f $as_sara pipewire -c filter-chain.conf > /run/desktop-test/filter-chains.log 2>&1" \
    || fail "could not start PipeWire's filter chains as sara"
all_chains_loaded() {
    in_guest "$as_sara pw-cli ls Node" > "$work/filter-chain-nodes.log" 2>&1 || true
    for chain in $filter_chains; do
        grep -q "node.name = \"$chain\"" "$work/filter-chain-nodes.log" || return 1
    done
}
deadline=$(($(date +%s) + 30))
until all_chains_loaded; do
    if [ "$(date +%s)" -ge "$deadline" ]; then
        in_guest "cat /run/desktop-test/filter-chains.log" > "$work/filter-chains.log" 2>&1 || true
        fail "not every filter chain loaded ($filter_chains); see $work/filter-chain-nodes.log and $work/filter-chains.log"
    fi
    sleep 2
done
# Through ALSA, whose default device is PipeWire, to the chain's node
# (PIPEWIRE_NODE): PipeWire's own player is built without
for chain in $filter_chains; do
    in_guest "$as_sara PIPEWIRE_NODE=$chain aplay -q /usr/share/sounds/alsa/Front_Center.wav" \
        >> "$work/filter-chain-play.log" 2>&1 \
        || fail "could not play through the $chain filter chain; see $work/filter-chain-play.log"
done
in_guest "$as_sara pw-dump" > "$work/filter-chain-dump.json" 2>&1 || true
in_guest "cat /run/desktop-test/filter-chains.log" > "$work/filter-chains.log" 2>&1 || true
chains_failed=no
grep -q '"state": "error"' "$work/filter-chain-dump.json" && chains_failed=yes
grep -q '^\[E\]' "$work/filter-chains.log" && chains_failed=yes
if [ $chains_failed = yes ]; then
    fail "a filter chain failed when sound went through it; see $work/filter-chains.log and $work/filter-chain-dump.json"
fi
# and gone, with their configuration, before the person's own sound is
# tested further: four sinks left would be WirePlumber's to choose from
in_guest "pkill -u sara -f 'pipewire -c filter-chain.conf'; rm -f ~sara/.config/pipewire/filter-chain.conf.d/bunix-test*.conf" || true
chains_ended() {
    ! in_guest "pgrep -u sara -f 'pipewire -c filter-chain.conf'" > /dev/null
}
deadline=$(($(date +%s) + 20))
until chains_ended; do
    [ "$(date +%s)" -lt "$deadline" ] || fail "the filter chains' PipeWire did not end"
    sleep 1
done
echo "  sound went through filter chains of lsp-plugins, bankstown, triforce and the convolver"
[ -z "${j293_report:-}" ] || echo "$j293_report"
# PipeWire's sound thread at a real-time priority (SCHED_FIFO or RR, the
# 41st field of its stat), which the session's limits allow
# (desktop/wireplumber.sh): without it, sound crackles on a busy machine
pipewire_pid=$(in_guest "pgrep -u sara -x pipewire" | head -n 1)
policies=$(in_guest "for thread in /proc/$pipewire_pid/task/*; do grep -q '^data-loop' \$thread/comm && cut -d' ' -f41 \$thread/stat; done" || true)
case " $(echo $policies) " in
    *" 1 "*|*" 2 "*) echo "  PipeWire's sound thread runs at a real-time priority" ;;
    *) fail "PipeWire's sound thread has no real-time priority (policies: ${policies:-none})" ;;
esac

echo "5. the terminal, FUSE and Flatpak"
# Alacritty in sara's session, on niri's Wayland socket, left open for a
# picture: started apart from this ssh (setsid), which would otherwise
# wait for it.  The file it makes says it ran its command.
sara_runtime=/run/user/$(in_guest "id -u sara")
wayland_display=$(in_guest "ls $sara_runtime | grep -x 'wayland-[0-9]*' | head -n 1")
[ -n "$wayland_display" ] || fail_with_login_log "sara's niri has no Wayland socket in $sara_runtime"
in_guest "setsid -f $as_sara WAYLAND_DISPLAY=$wayland_display \
    alacritty -e sh -c 'touch $sara_runtime/alacritty-ran; exec sleep 120' > /run/desktop-test/alacritty.log 2>&1" \
    || fail "could not start Alacritty as sara"
in_guest "timeout 30 sh -c 'until [ -e $sara_runtime/alacritty-ran ]; do sleep 1; done'" \
    || { in_guest "cat /run/desktop-test/alacritty.log" > "$work/alacritty.log" 2>&1 || true
         fail "Alacritty did not run its command; see $work/alacritty.log"; }
# its window, which niri lists once Alacritty has drawn into it
alacritty_window_shown() {
    in_guest "NIRI_SOCKET=$sara_socket niri msg windows" > "$work/windows.log" 2>&1 || true
    grep -q 'App ID: "Alacritty"' "$work/windows.log"
}
deadline=$(($(date +%s) + 30))
until alacritty_window_shown; do
    if [ "$(date +%s)" -ge "$deadline" ]; then
        in_guest "cat /run/desktop-test/alacritty.log" > "$work/alacritty.log" 2>&1 || true
        fail "niri shows no window of Alacritty's; see $work/windows.log and $work/alacritty.log"
    fi
    sleep 2
done
echo "  Alacritty opened a window"
sleep $qs_draws_its_first_frame
take_picture sara "$sara_socket" "$work/terminal.png"
echo "  the terminal: $work/terminal.png"
in_guest "pkill -u sara -x alacritty" || true

# fusermount3 set-user-id, as the extension's file system says, and
# libfuse 2 with fusermount by its old name
in_guest "stat -c %A /usr/bin/fusermount3; readlink /usr/bin/fusermount; ls /usr/lib/*/libfuse.so.2" \
    > "$work/fuse.log" 2>&1 || true
grep -q '^-rwsr-xr-x$' "$work/fuse.log" || fail "fusermount3 is not set-user-id; see $work/fuse.log"
grep -q '^fusermount3$' "$work/fuse.log" || fail "fusermount is not fusermount3; see $work/fuse.log"
grep -q 'libfuse\.so\.2$' "$work/fuse.log" || fail "libfuse 2 is not there; see $work/fuse.log"
# libfuse's example, mounted and read by sara, who is not root: with
# libfuse 3, and with libfuse 2, which runs fusermount3 by its old name
for program in fuse-hello fuse2-hello; do
    in_guest "cat > /run/desktop-test/$program && chmod 755 /run/desktop-test/$program" < "$work/$program"
    in_guest "$as_sara sh -c 'mkdir -p /tmp/$program && /run/desktop-test/$program /tmp/$program &&
        cat /tmp/$program/hello; fusermount3 -u /tmp/$program'" > "$work/$program.log" 2>&1 \
        || fail "sara could not mount a FUSE file system with $program; see $work/$program.log"
    grep -q '^Hello World!$' "$work/$program.log" \
        || fail "$program's file system said not what it has; see $work/$program.log"
done
echo "  sara mounted FUSE file systems with libfuse 3 and 2, and read them"

# Flatpak (docs/flatpak.md).  The machine has no network: nothing is
# installed from Flathub, and what is tested is what an install needs.
# Flathub is the system installation's remote from its first use.
in_guest "flatpak remotes --system --columns=name,url" > "$work/flatpak-remotes.log" 2>&1 \
    || fail "flatpak could not list its remotes; see $work/flatpak-remotes.log"
grep -q "^flathub[[:space:]]*https://dl.flathub.org/repo/" "$work/flatpak-remotes.log" \
    || fail "Flathub is not the system installation's remote; see $work/flatpak-remotes.log"
# Flathub's key is in the remote's keyring, where OSTree looks for it when
# it checks a signature: an empty one refuses everything from Flathub.
in_guest "ostree --repo=/var/lib/flatpak/repo remote gpg-list-keys flathub" > "$work/flatpak-key.log" 2>&1 \
    || fail "OSTree could not list the keys of Flathub's remote; see $work/flatpak-key.log"
grep -q 'UID: Flathub Repo Signing Key' "$work/flatpak-key.log" \
    || fail "Flathub's key is not in its remote's keyring; see $work/flatpak-key.log"
# The system helper, which installs for the whole machine, is started by
# the system bus when a program asks for its name, and has its user.
in_guest "busctl call org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus StartServiceByName su org.freedesktop.Flatpak.SystemHelper 0 &&
    systemctl is-active flatpak-system-helper.service && id flatpak" > "$work/flatpak-helper.log" 2>&1 \
    || { in_guest "journalctl -b --no-pager -u flatpak-system-helper.service" >> "$work/flatpak-helper.log" 2>&1 || true
        fail "the system bus did not start Flatpak's system helper; see $work/flatpak-helper.log"; }
# The sandbox: bubblewrap, not set-user-id, makes one for sara from the
# kernel's user namespaces
in_guest "$as_sara bwrap --ro-bind / / --dev /dev --proc /proc --unshare-all --die-with-parent sh -c 'echo in a sandbox'" \
    > "$work/bwrap.log" 2>&1 || fail "bubblewrap could not make a sandbox for sara; see $work/bwrap.log"
grep -q '^in a sandbox$' "$work/bwrap.log" || fail "bubblewrap's sandbox ran nothing; see $work/bwrap.log"
# The desktop portal answers on sara's session bus, which starts it:
# NetworkMonitor, which needs no backend, and OpenURI, which the portal
# has only with a backend's app chooser (GTK's, docs/flatpak.md).
portal_has() {
    in_guest "$as_sara busctl --user get-property org.freedesktop.portal.Desktop /org/freedesktop/portal/desktop org.freedesktop.portal.$1 version" \
        > "$work/portal.log" 2>&1 || fail "the desktop portal does not answer on sara's session bus; see $work/portal.log"
    grep -q '^u [0-9]' "$work/portal.log" || fail "the desktop portal has no $1; see $work/portal.log"
}
portal_has NetworkMonitor
portal_has OpenURI
# A link opened through OpenURI goes to sara's browser: the application
# their mimeapps.list names for https, found by GIO in the portal as
# xdg-open's test above has xdg-mime find it.  The browser is the test's:
# it writes down the link it was given (the machine has no network, and
# no browser).  The portal is running already, and sees the new files as
# a newly installed browser's: so the link is sent again until it gets
# there.
in_guest "$as_sara sh -s" > "$work/open-uri.log" 2>&1 <<'EOF' || fail "could not give sara the test's browser; see $work/open-uri.log"
set -e
mkdir -p ~/.config ~/.local/share/applications ~/.local/bin
printf '#!/bin/sh\necho "$1" > %s/.local/share/bunix-test-opened\n' ~ > ~/.local/bin/bunix-test-browser
chmod 755 ~/.local/bin/bunix-test-browser
printf '[Desktop Entry]\nType=Application\nName=bunix test browser\nExec=%s/.local/bin/bunix-test-browser %%u\nMimeType=x-scheme-handler/https;\n' ~ \
    > ~/.local/share/applications/bunix-test-browser.desktop
printf '[Default Applications]\nx-scheme-handler/https=bunix-test-browser.desktop\n' > ~/.config/mimeapps.list
EOF
link=https://example.org/bunix-test
link_opened() {
    in_guest "$as_sara busctl --user call org.freedesktop.portal.Desktop /org/freedesktop/portal/desktop org.freedesktop.portal.OpenURI OpenURI 'ssa{sv}' '' $link 0" \
        >> "$work/open-uri.log" 2>&1 || return 1
    sleep 2
    opened=$(in_guest "cat ~sara/.local/share/bunix-test-opened 2> /dev/null" || true)
    [ "$opened" = "$link" ]
}
deadline=$(($(date +%s) + 30))
until link_opened; do
    if [ "$(date +%s)" -ge "$deadline" ]; then
        in_guest "journalctl -b --no-pager _UID=\$(id -u sara) | grep -i portal" >> "$work/open-uri.log" 2>&1 || true
        fail "a link opened through the portal did not reach sara's browser; see $work/open-uri.log"
    fi
done
echo "  the portal opens a link in sara's browser, through GTK's backend"
# Signatures: OSTree checks Flathub's through GPGME, which runs Sequoia's
# gpg in /usr/lib/sequoia-gpg; /usr/bin/gpg stays the system's, which
# checks updates with sqv, and there is no GnuPG (docs/flatpak.md).
# Sequoia's gpg takes Flathub's key, from the remote's file, in a home of
# its own, as OSTree has it do.  Sent to bash on standard input: root's
# shell is fish.
in_guest bash -s <<'OPENPGP' \
    > "$work/openpgp.log" 2>&1 || fail "Sequoia's gpg could not take Flathub's key; see $work/openpgp.log"
set -e
head -2 /usr/bin/gpg
if command -v gpgconf || [ -e /usr/lib/gnupg ]; then echo "GnuPG is here"; fi
/usr/lib/sequoia-gpg/gpg --version | head -1
home=$(mktemp -d)
sed -n 's/^GPGKey=//p' /usr/share/flatpak/remotes.d/flathub.flatpakrepo | base64 -d > "$home/flathub.gpg"
/usr/lib/sequoia-gpg/gpg --homedir "$home" --batch --import "$home/flathub.gpg"
/usr/lib/sequoia-gpg/gpg --homedir "$home" --batch --list-keys --with-colons
rm -rf "$home"
OPENPGP
grep -q '^# bunix has no GnuPG' "$work/openpgp.log" \
    || fail "/usr/bin/gpg is not the system's own with the extension merged; see $work/openpgp.log"
! grep -q '^GnuPG is here$' "$work/openpgp.log" \
    || fail "the desktop extension brings GnuPG; see $work/openpgp.log"
grep -q '^gpg (GnuPG-compatible' "$work/openpgp.log" \
    || fail "/usr/lib/sequoia-gpg/gpg is not Sequoia's gpg; see $work/openpgp.log"
grep -q '^uid:.*Flathub Repo Signing Key' "$work/openpgp.log" \
    || fail "Sequoia's gpg did not list Flathub's key; see $work/openpgp.log"
echo "  Flathub is Flatpak's remote, its system helper starts, bubblewrap makes a sandbox, and Sequoia's gpg reads Flathub's key"

echo "6. another console"
# Pressed on the machine's keyboard, as type_on_keyboard types
press_on_keyboard() {
    printf 'sendkey %s\n' "$1" | in_machine_directory "python3 monitor.py" \
        || fail "could not press $1 on the machine's keyboard (is python3 where QEMU runs?)"
}
# What tty2 has on its screen (/dev/vcs2), and which console is shown:
# for the prompts that come and go, not a time to wait out
tty2_shows() {
    in_guest "cat /sys/class/tty/tty0/active; cat /dev/vcs2" > "$work/tty2.log" 2>&1 || true
    tty2_is_shown=no
    grep -q '^tty2$' "$work/tty2.log" && tty2_is_shown=yes
    has_the_text=no
    grep -q -F "$1" "$work/tty2.log" && has_the_text=yes
    [ $tty2_is_shown = yes ] && [ $has_the_text = yes ]
}
# wait_for_tty2_to_show <text> <what is wrong if it does not>
wait_for_tty2_to_show() {
    deadline=$(($(date +%s) + 30))
    until tty2_shows "$1"; do
        [ "$(date +%s)" -lt "$deadline" ] || fail "$2; see $work/tty2.log"
        sleep 2
    done
}
# niri hands the screen over when it is asked to, and logind then starts
# what the console has (system/usr/lib/systemd/system/autovt@.service).
# sara has a password, so it asks for a login (usr/lib/bunix/console-shell).
press_on_keyboard ctrl-alt-f2
wait_for_tty2_to_show "login:" "Ctrl+Alt+F2 shows no login prompt on tty2"
type_on_keyboard sara
wait_for_tty2_to_show "Password:" "login on tty2 did not ask for sara's password"
type_on_keyboard secret
sara_has_a_session_on_tty2() {
    in_guest "loginctl list-sessions --no-legend" > "$work/sessions.log" 2>&1 || true
    grep -q " sara .* tty2 " "$work/sessions.log"
}
deadline=$(($(date +%s) + 20))
until sara_has_a_session_on_tty2; do
    [ "$(date +%s)" -lt "$deadline" ] || fail "sara could not log in on tty2; see $work/sessions.log"
    sleep 2
done
echo "  Ctrl+Alt+F2 shows a login prompt on tty2, and sara logged in there"
# and Ctrl+Alt+F1 the desktop again, which kept running
press_on_keyboard ctrl-alt-f1
desktop_is_back() {
    in_guest "cat /sys/class/tty/tty0/active; systemctl is-active greetd.service" > "$work/tty1.log" 2>&1 || true
    tty1_is_shown=no
    grep -q '^tty1$' "$work/tty1.log" && tty1_is_shown=yes
    greetd_runs=no
    grep -q '^active$' "$work/tty1.log" && greetd_runs=yes
    [ $tty1_is_shown = yes ] && [ $greetd_runs = yes ]
}
deadline=$(($(date +%s) + 20))
until desktop_is_back; do
    [ "$(date +%s)" -lt "$deadline" ] || fail "Ctrl+Alt+F1 did not bring the desktop back; see $work/tty1.log"
    sleep 2
done
in_guest "NIRI_SOCKET=$sara_socket niri msg outputs" > "$work/outputs.log" 2>&1 \
    || fail "sara's niri does not answer after the switch back; see $work/outputs.log"
echo "  Ctrl+Alt+F1 brings sara's desktop back"

in_guest systemctl poweroff || true
wait "$qemu" || true
echo "desktop-test.sh: passed"
