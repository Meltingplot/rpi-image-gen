#!/bin/sh
# Print the fields of Raspberry Pi Connect's form for a new deployment
# artefact (Remote update > New deployment artefact), for the release notes of
# an image, in the order the form asks for them:
#
#   Name                          the image and its version
#   URI                           the update bundle as a release asset
#   Manifest SHA-256 checksum     the SHA-256 of _manifest_.yaml in the bundle
#   Allow deployment to older devices
#   SHA-256 checksum              the SHA-256 of the whole bundle
#
# Each value stands in a code block of its own, which GitHub shows with a copy
# button, so the form is filled from the release page without editing.
#
# otamaker writes both checksums beside the bundle when it packs it
# (image/gpt/ab_userdata/image.d/hooks/postimage05-pack-update):
# <bundle>.manifest.sha256sum holds the one of _manifest_.yaml, the manifest of
# bundle format 2, and <bundle>.sha256sum the one of the whole archive. Neither
# has anything to do with manifest.zst, the package list of the image. A device
# whose rpi-connect-ota is older than 2.0.0 checks the whole archive (so says
# the form), which is why the box for older devices stays ticked; 1.3.18 cannot
# read a bundle with the manifest alone, which is why connectota.bfmt in
# config/mp-base.yaml packs both formats.
#
# Usage: connect-artefact.sh <release dir> <image>-<version> <download URL of the release>
#
# The release directory is what the release publishes: the bundle
# <image>-<version>.update.tar.zst, its two checksum files and SHA256SUMS.
# mp-bundle-guard on the device tells the image of a bundle by that file name,
# so the URI keeps it.

set -eu

die() { echo "connect-artefact: $*" >&2; exit 1; }

[ $# -eq 3 ] || die "usage: connect-artefact.sh <release dir> <image>-<version> <download URL of the release>"
dir=$1
name=$2
base=${3%/}
bundle=$name.update.tar.zst

[ -f "$dir/$bundle" ] || die "$dir/$bundle is missing, so the URI would name no asset of the release"

# The first field of a checksum file, which has to be a SHA-256 in hex.
sha256_of() {
   [ -f "$1" ] || die "$1 is missing"
   h=$(awk '{ print $1; exit }' "$1")
   case $h in
      '' | *[!0-9a-f]*) die "$1 holds no SHA-256: '$h'" ;;
   esac
   [ ${#h} -eq 64 ] || die "$1 holds no SHA-256: '$h'"
   echo "$h"
}

manifest=$(sha256_of "$dir/$bundle.manifest.sha256sum")
whole=$(sha256_of "$dir/$bundle.sha256sum")

# SHA256SUMS lists the bundle too, and the release page offers both: they
# have to agree.
[ -f "$dir/SHA256SUMS" ] || die "$dir/SHA256SUMS is missing"
listed=$(awk -v f="$bundle" '$2 == f { print $1 }' "$dir/SHA256SUMS")
[ "$listed" = "$whole" ] ||
   die "$bundle.sha256sum says $whole, SHA256SUMS says '$listed'"

field() {
   printf '**%s**\n\n```\n%s\n```\n\n' "$1" "$2"
}

printf '### Raspberry Pi Connect\n\n'
printf 'Remote update > New deployment artefact, field by field:\n\n'
field 'Name' "$name"
field 'URI' "$base/$bundle"
field 'Manifest SHA-256 checksum' "$manifest"
printf '**Allow deployment to older devices**: ticked. A device checks the bundle\n'
printf 'with the rpi-connect-ota of the image it runs now, and one older than 2.0.0\n'
printf 'checks the whole archive against the checksum below.\n\n'
field 'SHA-256 checksum' "$whole"
