#!/usr/bin/env bats
# scripts/verify-distfile.sh with a stub curl serving fixture bytes.

load helpers

setup() {
    OV="$BATS_TEST_TMPDIR/checkout"
    mk_overlay "$OV" testov
    stub_bin
    SRV="$BATS_TEST_TMPDIR/srv"
    mkdir -p "$SRV"
    printf 'the real tarball\n' > "$SRV/good"
    printf 'a stale copy!!!!\n' > "$SRV/stale"      # same size, other bytes
    f=foo-1.0.tar.gz
    sz=$(stat -c %s "$SRV/good")
    b2=$(b2sum "$SRV/good" | cut -d' ' -f1)
    sha=$(sha512sum "$SRV/good" | cut -d' ' -f1)
    echo "DIST $f $sz BLAKE2B $b2 SHA512 $sha" > "$OV/dev-util/foo/Manifest"
    # Stub curl: serves $SRV/<last path segment of the URL>; a URL containing
    # "geo" is redirected to mirror.example.net where the file is missing; HEAD
    # requests always "succeed", which is exactly why the script must not use them.
    stub curl \
        'out="" fmt="" uri=""' \
        'while (( $# )); do case "$1" in -o) out="$2"; shift;; -w) fmt="$2"; shift;; --max-time) shift;; -I|--head) echo "HTTP/2 200"; exit 0;; --) uri="$2"; shift;; -*) ;; *) uri="$1";; esac; shift; done' \
        'echo "$uri" >> "'"$BATS_TEST_TMPDIR"'/curl.log"' \
        'name="${uri##*/}"; final="$uri"' \
        '[[ "$uri" == *geo* ]] && { final="https://mirror.example.net/pub/$name"; name=missing; }' \
        'if [[ -f "'"$SRV"'/$name" ]]; then cp "'"$SRV"'/$name" "$out"; code=200; else : > "$out"; code=404; fi' \
        'printf "%s %s" "$code" "$final"'
    EB="$OV/dev-util/foo/foo-1.0.ebuild"
}

map() { printf '%s\n' "$@" > "$BATS_TEST_TMPDIR/map"; export BENTOO_DEV_FETCHMAP_FILE="$BATS_TEST_TMPDIR/map"; }

@test "--help says GET, never HEAD" {
    run "$SCRIPTS/verify-distfile.sh" --help
    [ "$status" -eq 0 ]
    [[ "$output" == *"never trust HEAD"* ]]
}

@test "PASS when a URI serves the Manifest's exact bytes" {
    map "foo-1.0.tar.gz https://example.org/good"
    run "$SCRIPTS/verify-distfile.sh" "$EB"
    [ "$status" -eq 0 ]
    [[ "$output" == *"OK  https://example.org/good"* ]]
    [[ "${lines[-1]}" == "VERDICT: PASS"* ]]
}

@test "a geo-redirect to a mirror without the file is a FAIL with the final URL and fallbacks" {
    map "foo-1.0.tar.gz https://download.example.org/geo/foo-1.0.tar.gz"
    run "$SCRIPTS/verify-distfile.sh" "$EB"
    [ "$status" -eq 1 ]
    [[ "$output" == *"FAIL HTTP 404  https://download.example.org/geo/foo-1.0.tar.gz -> https://mirror.example.net/pub/foo-1.0.tar.gz"* ]]
    [[ "$output" == *"https://distfiles.gentoo.org/distfiles/"*"/foo-1.0.tar.gz"* ]]
    [[ "$output" == *"was sent to mirror.example.net"* ]]
}

@test "same size, different bytes: a hash mismatch, not a pass" {
    map "foo-1.0.tar.gz https://example.org/stale"
    run "$SCRIPTS/verify-distfile.sh" "$EB"
    [ "$status" -eq 1 ]
    [[ "$output" == *"FAIL BLAKE2B MISMATCH  https://example.org/stale"* ]]
}

@test "a second URI rescues a dead first one; a Manifest target checks the whole dir" {
    map "foo-1.0.tar.gz https://dead.example.org/nothing" "foo-1.0.tar.gz https://example.org/good"
    run "$SCRIPTS/verify-distfile.sh" "$OV/dev-util/foo/Manifest"
    [ "$status" -eq 0 ]
    [[ "$output" == *"FAIL HTTP 404  https://dead.example.org/nothing"* ]]
    [[ "$output" == *"OK  https://example.org/good"* ]]
}

@test "a size mismatch and a distfile missing from the Manifest are reported" {
    printf 'short\n' > "$BATS_TEST_TMPDIR/srv/short"
    map "foo-1.0.tar.gz https://example.org/short" "extra-1.tar.gz https://example.org/good"
    run "$SCRIPTS/verify-distfile.sh" "$EB"
    [ "$status" -eq 1 ]
    [[ "$output" == *"FAIL SIZE MISMATCH"* ]]
    [[ "$output" == *"NOT IN MANIFEST"* ]]
}

@test "the optional distfile argument restricts the check" {
    map "foo-1.0.tar.gz https://example.org/good" "other-2.tar.gz https://example.org/missing"
    run "$SCRIPTS/verify-distfile.sh" "$EB" foo-1.0.tar.gz
    [ "$status" -eq 0 ]
    run grep -c missing "$BATS_TEST_TMPDIR/curl.log"
    [ "$output" = 0 ]
}
