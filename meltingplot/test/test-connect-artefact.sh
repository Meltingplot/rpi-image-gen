#!/bin/sh
# Tests for ci/connect-artefact.sh, on a release directory with the files
# otamaker and hooks/deploy20-mp-release write beside the bundle.
#
# What matters: every field of Connect's form comes out in the form's order,
# each value alone in a code block, the URI keeps the bundle's file name, and
# a checksum that is missing, malformed or differs from SHA256SUMS stops the
# notes instead of ending up in them.

set -eu

here=$(dirname "$(readlink -f "$0")")
script="$here/../ci/connect-artefact.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

fail=0
check() {
   if [ "$2" = "$3" ]; then
      printf 'ok   %s\n' "$1"
   else
      printf 'FAIL %s\n     expected: %s\n     got:      %s\n' "$1" "$2" "$3"
      fail=1
   fi
}

name=mp-duet-pi5-0.1.0-rc.92
bundle=$name.update.tar.zst
base=https://github.com/Meltingplot/rpi-image-gen/releases/download/duet-pi5/v0.1.0-rc.92
manifest=32ff3f31aae204e745aeb7df3b5db580843d22dc22d62fb339faecbe0e5abaf0
whole=d27e15a06117428d4d2a565bbd23c1c4faff4c83b16a854b9f1e0c1a2d9f9ad2

# A release directory as the workflow collects it, with $1 as the bundle's
# own checksum file and $2 as its line in SHA256SUMS.
setup() {
   rm -rf "$tmp/rel"
   mkdir -p "$tmp/rel"
   : > "$tmp/rel/$bundle"
   echo "$manifest" > "$tmp/rel/$bundle.manifest.sha256sum"
   echo "$1" > "$tmp/rel/$bundle.sha256sum"
   {
      echo "52f2d110ff8186a00230a8aa81b9a67a8132262724364acad29b9418194eee46  manifest.zst"
      echo "$2  $bundle"
   } > "$tmp/rel/SHA256SUMS"
}
run() {
   status=0
   sh "$script" "$@" > "$tmp/out" 2> "$tmp/err" || status=$?
}
# The line after the opening fence of the code block below **$1**.
value() {
   awk -v f="**$1**" '$0 == f { s = 1; next } s && /^```$/ { getline; print; exit }' "$tmp/out"
}

# --- a release as the workflow publishes it ---------------------------------

setup "$whole" "$whole"
run "$tmp/rel" "$name" "$base"
check "succeeds" 0 "$status"
check "the name is the image and its version" "$name" "$(value Name)"
check "the URI is the bundle's release asset" "$base/$bundle" "$(value URI)"
check "the manifest checksum is otamaker's" "$manifest" "$(value 'Manifest SHA-256 checksum')"
check "the checksum is the whole archive's" "$whole" "$(value 'SHA-256 checksum')"
check "the fields come in the order of the form" \
   "Name URI Manifest SHA-256 checksum Allow deployment to older devices SHA-256 checksum" \
   "$(sed -n 's/^\*\*\([^*]*\)\*\*.*/\1/p' "$tmp/out" | tr '\n' ' ' | sed 's/ $//')"
check "the box for older devices is ticked" 1 \
   "$(grep -c '^\*\*Allow deployment to older devices\*\*: ticked\.' "$tmp/out")"
check "every value stands alone in a code block" 8 "$(grep -c '^```$' "$tmp/out")"
check "the package list's checksum is not offered" 0 "$(grep -c 52f2d110 "$tmp/out" || true)"

run "$tmp/rel" "$name" "$base/"
check "a trailing slash of the URL does not double" "$base/$bundle" "$(value URI)"

# --- what has to stop the notes ---------------------------------------------

setup "$whole" "$whole"
rm "$tmp/rel/$bundle"
run "$tmp/rel" "$name" "$base"
check "a missing bundle stops it" 1 "$status"

setup "$whole" "$whole"
rm "$tmp/rel/$bundle.manifest.sha256sum"
run "$tmp/rel" "$name" "$base"
check "a missing manifest checksum stops it" 1 "$status"

setup "$whole" "$whole"
echo "${manifest%?}" > "$tmp/rel/$bundle.manifest.sha256sum"
run "$tmp/rel" "$name" "$base"
check "a short manifest checksum stops it" 1 "$status"

setup "$whole" "$whole"
echo "$manifest" | tr a-f A-F > "$tmp/rel/$bundle.manifest.sha256sum"
run "$tmp/rel" "$name" "$base"
check "a checksum not in lower-case hex stops it" 1 "$status"

setup "$whole" "$manifest"
run "$tmp/rel" "$name" "$base"
check "a checksum SHA256SUMS does not list stops it" 1 "$status"
check "and says which two disagree" 1 "$(grep -c "SHA256SUMS says '$manifest'" "$tmp/err")"
check "and prints no notes" "" "$(cat "$tmp/out")"

setup "$whole" "$whole"
echo "$whole  $bundle" > "$tmp/rel/$bundle.sha256sum"
run "$tmp/rel" "$name" "$base"
check "a checksum file with a file name after the hash is read" "$whole" "$(value 'SHA-256 checksum')"

run "$tmp/rel" "$name"
check "a missing argument stops it" 1 "$status"

exit $fail
