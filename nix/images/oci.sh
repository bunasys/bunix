# Makes an OCI image (images/oci.nix): its layers, the JSON that says what
# they are, and all of it as one tar file in OCI's image layout.
#
#   $image_name               bunix or bunix-dev: what `docker load` tags it
#   $version                  the release, the tag
#   $architecture             OCI's name for it: arm64 or amd64
#   $system_archive           the system's initramfs.cpio.gz, the first layer
#   $extension_file_systems   an erofs file system a layer, laid over it in
#                             this order
set -euo pipefail
cd /build
blobs=/build/layout/blobs/sha256
mkdir -p $blobs

# Every file root's and of the time files in the store have, in an order
# that is the same at every build: GNU tar, which bsdtar is not, can be
# told all three.
deterministic_tar() {
    tar --sort=name --owner=0 --group=0 --numeric-owner --mtime=@1 "$@"
}

# A blob is a file named by its sha256.  Prints the two things a
# descriptor says of it: that name, and its size.
store_blob() {
    local file=$1
    local digest size
    digest=sha256:$(sha256sum $file | cut -d' ' -f1)
    size=$(stat -c %s $file)
    mv $file $blobs/${digest#sha256:}
    echo "$digest $size"
}

# A layer is a tar file gzip'd; the config names it by the sha256 of the
# tar file before it was (its diff id).  One line a layer, in order, in
# /build/layers: its blob's digest and size, and its diff id.
add_layer() {
    local tar_file=$1
    local diff_id
    diff_id=sha256:$(sha256sum $tar_file | cut -d' ' -f1)
    # -n: no name and no time in gzip's header, which would make each
    # build's blob another
    gzip -6 -n $tar_file
    echo "$(store_blob $tar_file.gz) $diff_id" >> /build/layers
}

# ---- The system --------------------------------------------------------------

# The archive a kernel unpacks is the whole system already, its modes and
# set-user-id programs as they are to be: bsdtar writes it out again as
# a tar file, entry by entry, in the order it has them.
bsdtar -c --format=gnutar -f system.tar @$system_archive

# What a container has no use for, as it starts no machine: what a kernel
# runs (/init), where a root partition is mounted (/sysroot), the console
# its runtime makes, the kernel's modules (x86), and the firmware drivers
# load into devices.  Taken out of the tar file by GNU tar, which matches
# a name whole and from the start, and takes a directory's contents with
# it; bsdtar's --exclude matches anywhere in a path, and would take
# usr/bin/init for /init.
machine_only_paths="init sysroot dev/console usr/lib/modules usr/lib/firmware"
tar -tf system.tar > system-before
in_this_system=
for path in $machine_only_paths; do
    # --delete fails on a name the archive does not have: arm64 has no
    # modules
    if grep -q -x -e "$path" -e "$path/" system-before; then
        in_this_system="$in_this_system $path"
    fi
done
tar --delete -f system.tar $in_this_system

# What went is those, and nothing else.
tar -tf system.tar > system-after
comm -23 <(sort system-before) <(sort system-after) > system-taken
not_machine_only=$(grep -v -x -E "($(echo $machine_only_paths | tr ' ' '|'))(/.*)?" system-taken || true)
if [ -n "$not_machine_only" ]; then
    echo "$not_machine_only" >&2
    echo "oci.sh: the system's layer lost the paths above" >&2
    exit 1
fi
left_behind=$(grep -x -E "($(echo $machine_only_paths | tr ' ' '|'))(/.*)?" system-after || true)
if [ -n "$left_behind" ]; then
    echo "$left_behind" >&2
    echo "oci.sh: the system's layer still has the paths above" >&2
    exit 1
fi
add_layer system.tar

# ---- The extensions ----------------------------------------------------------

# Each as sysext has it: usr/ laid over the system's.  Unpacked by a build
# user, the file system's files keep their modes but for set-user-id,
# which a build cannot set: an extension that has such a program would
# lose it here, and fsck.erofs fails on the chmod.
number=0
for file_system in $extension_file_systems; do
    number=$((number + 1))
    tree=/build/extension-$number
    fsck.erofs --extract=$tree $file_system
    # sysext merges /usr and nothing else (and /opt, which bunix's
    # extensions do not have): a layer of more would put in a container
    # what a system does not have
    tops=$(cd $tree && find . -mindepth 1 -maxdepth 1)
    if [ "$tops" != ./usr ]; then
        echo "$tops" >&2
        echo "oci.sh: $file_system has the above, not usr/ alone" >&2
        exit 1
    fi
    deterministic_tar -C $tree -cf extension-$number.tar usr
    add_layer extension-$number.tar
done

# ---- What says what the layers are --------------------------------------------

layer_type=application/vnd.oci.image.layer.v1.tar+gzip
config_type=application/vnd.oci.image.config.v1+json
manifest_type=application/vnd.oci.image.manifest.v1+json
index_type=application/vnd.oci.image.index.v1+json

layer_descriptors=
diff_ids=
while read -r digest size diff_id; do
    layer_descriptors="$layer_descriptors${layer_descriptors:+,}
    {\"mediaType\": \"$layer_type\", \"digest\": \"$digest\", \"size\": $size}"
    diff_ids="$diff_ids${diff_ids:+, }\"$diff_id\""
done < /build/layers

# How a container starts: bash, as root, in the C.UTF-8 locale the system
# gives every session.  /usr/local/bin first, as the system has it, for
# what a person installs there.
cat > config.json <<EOF
{
  "architecture": "$architecture",
  "os": "linux",
  "config": {
    "Env": ["PATH=/usr/local/bin:/usr/bin", "LANG=C.UTF-8"],
    "Cmd": ["/usr/bin/bash", "-l"],
    "WorkingDir": "/root",
    "Labels": {
      "org.opencontainers.image.title": "$image_name",
      "org.opencontainers.image.version": "$version"
    }
  },
  "rootfs": {"type": "layers", "diff_ids": [$diff_ids]}
}
EOF
read -r config_digest config_size < <(store_blob config.json)

cat > manifest.json <<EOF
{
  "schemaVersion": 2,
  "mediaType": "$manifest_type",
  "config": {"mediaType": "$config_type", "digest": "$config_digest", "size": $config_size},
  "layers": [$layer_descriptors
  ]
}
EOF
read -r manifest_digest manifest_size < <(store_blob manifest.json)

# The tag: io.containerd.image.name is what docker and podman load name
# the image by; ref.name, the tag alone, is OCI's own.
cat > layout/index.json <<EOF
{
  "schemaVersion": 2,
  "mediaType": "$index_type",
  "manifests": [
    {
      "mediaType": "$manifest_type",
      "digest": "$manifest_digest",
      "size": $manifest_size,
      "platform": {"architecture": "$architecture", "os": "linux"},
      "annotations": {
        "io.containerd.image.name": "docker.io/library/$image_name:$version",
        "org.opencontainers.image.ref.name": "$version"
      }
    }
  ]
}
EOF
echo '{"imageLayoutVersion": "1.0.0"}' > layout/oci-layout

mkdir -p $out
deterministic_tar -C layout -cf $out/$image_name-$version.$architecture.oci.tar \
    oci-layout index.json blobs
