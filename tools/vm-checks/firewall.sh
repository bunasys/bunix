# The firewall on a running bunix: run on it, as root, by
#
#   BUNIX_CHECK_SCRIPT=tools/vm-checks/firewall.sh tools/boot-vm.sh disk check
#
# nftables.service has loaded files/rootfs/usr/lib/bunix/firewall.nft:
# what comes in is dropped unless a rule takes it.  sshd's port is one,
# opened by sshd-firewall while sshd runs; this check reaches the machine
# over SSH, so a firewall that kept it closed fails before it starts.  An
# admin's port in /etc/nftables.d/ opens on a reload, as the rules' own
# comment says; a port sshd moves to opens on sshd's reload; and with the
# firewall masked, sshd still starts.
#
# NOT checked: a packet from outside being dropped.  QEMU's user network
# lets in only the ports it forwards, so nothing else can be sent.
#
# This check's own connection outlives what it does to sshd: sshd leaves
# its sessions running (KillMode=process), and the rules take established
# connections.  It changes the machine it runs on: for one that is thrown
# away.
set -euo pipefail

fail() {
    echo "firewall.sh: FAILED: $*" >&2
    exit 1
}
input_rules() {
    nft list chain inet bunix input
}
# Rules read whole, then searched: piped into grep -q, nft can be cut off
# when grep stops at the first match, and pipefail takes that for a
# failure.
has_input_rule() {
    local rules
    rules=$(input_rules)
    grep -qF -- "$1" <<< "$rules"
}
# sshd-firewall reloads the rules without waiting (--no-block): what it
# changes shows a moment after sshd starts, stops or reloads.
# wait_for_rule <rule> present|absent
wait_for_rule() {
    local found
    for _ in $(seq 20); do
        found=absent
        has_input_rule "$1" && found=present
        [ "$found" = "$2" ] && return 0
        sleep 0.5
    done
    return 1
}
ssh_rule="tcp dport 22 accept"
admin_rule_file=/etc/nftables.d/firewall-check.nft
admin_rule="tcp dport 8080 accept"
trap 'rm -f "$admin_rule_file"' EXIT

echo "the firewall is up, and drops what no rule takes"
systemctl is-active --quiet nftables.service || fail "nftables.service is not active: $(systemctl status nftables.service --no-pager 2>&1 | tail -5)"
has_input_rule "policy drop;" || fail "the input chain does not drop: $(input_rules)"

echo "sshd's port is open while sshd runs"
has_input_rule "$ssh_rule" || fail "sshd's port is not open: $(input_rules)"

echo "a port in /etc/nftables.d/ opens on a reload, and closes"
mkdir -p /etc/nftables.d
echo "$admin_rule" > "$admin_rule_file"
systemctl reload nftables.service
has_input_rule "$admin_rule" || fail "the admin's port did not open: $(input_rules)"
rm "$admin_rule_file"
systemctl reload nftables.service
if has_input_rule "$admin_rule"; then
    fail "the admin's port stayed open after its file was removed"
fi

echo "sshd's port closes when sshd stops, and opens when it starts"
systemctl stop sshd.service
wait_for_rule "$ssh_rule" absent || fail "sshd's port stayed open with sshd stopped"
systemctl start sshd.service
wait_for_rule "$ssh_rule" present || fail "sshd's port did not open again: $(input_rules)"

# A second address with a port of its own, beside port 22, which this
# check's way back in needs
echo "a port sshd moves to opens on sshd's reload"
config=/etc/ssh/sshd_config
cp "$config" "$config.firewall-check"
printf 'ListenAddress 0.0.0.0:22\nListenAddress 0.0.0.0:2222\n' >> "$config"
systemctl reload sshd.service
wait_for_rule "tcp dport 2222 accept" present || fail "the port sshd moved to did not open: $(input_rules)"
mv "$config.firewall-check" "$config"
systemctl reload sshd.service
wait_for_rule "tcp dport 2222 accept" absent || fail "the port sshd left stayed open: $(input_rules)"

# Masking is the way to turn the firewall off (the image enables it in
# /usr); sshd-firewall must not then stop sshd from starting
echo "with the firewall masked, sshd still starts"
systemctl mask --runtime nftables.service
systemctl stop nftables.service
systemctl restart sshd.service
systemctl is-active --quiet sshd.service || fail "sshd did not start with the firewall masked: $(systemctl status sshd.service --no-pager 2>&1 | tail -5)"
systemctl unmask --runtime nftables.service
systemctl start nftables.service
wait_for_rule "$ssh_rule" present || fail "sshd's port is not open with the firewall back: $(input_rules)"
