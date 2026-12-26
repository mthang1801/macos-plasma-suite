# shellcheck shell=bash
# How the fixture gets into the guest's initrd. Sourced by run.sh and by
# pack_test.sh, so that the test packs exactly what a run packs.

# Hash the staged tree, including the hook and executables. Exclude only the
# run selection, written later and different for each boot.
fixture_hash() (
    set -o pipefail
    cd "$1" || exit 1
    LC_ALL=C tar --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner --exclude=./fixture/config -cf - . |
        sha256sum | cut -d' ' -f1
)

# A checkout can change between groups.
same_product() {
    awk '/^ISLAND_PRODUCT / { if (n++ && product != $0) bad=1; product=$0 }
         END {exit (bad || n != ARGC-1)}' "$@"
}

# pack_overlay OVERLAY OUT GROUP STAGE [STEP...]: writes what the guest is to
# run into OVERLAY/fixture/config and appends OVERLAY to OUT as a cpio archive
# whose files are root's.
pack_overlay() {
    local overlay=$1 out=$2 group=$3 stage=$4
    shift 4
    printf 'GROUP=%s\nSTAGE=%s\nSTEPS=%q\n' "$group" "$stage" "$*" >"$overlay/fixture/config"
    # The callers run under umask 077, and the guest's user is not root.
    chmod -R a+rX -- "$overlay"
    (cd "$overlay" && find . -print0 | cpio --null --quiet -o -H newc --owner=0:0) >>"$out"
}
