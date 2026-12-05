#!/usr/bin/env bats
# scripts/refresh-crates.sh with fixture sources and a stub pycargoebuild.

load helpers

setup() {
    OV="$BATS_TEST_TMPDIR/checkout"
    mk_overlay "$OV" testov
    stub_bin
    fake_etc_portage
    stub_portageq testov /var/db/repos/testov
    mkdir -p "$OV/dev-util/rtool" "$OV/dev-go/gtool"
    EB="$OV/dev-util/rtool/rtool-2.0.ebuild"
    cat > "$EB" <<'EBUILD'
# Copyright 2026
EAPI=8
CRATES="
	anyhow@1.0.80
	serde@1.0.190
"
inherit cargo
SRC_URI="https://example.org/${P}.tar.gz ${CARGO_CRATE_URIS}"
SLOT="0"
EBUILD
    SRC="$BATS_TEST_TMPDIR/src/rtool-2.0"
    mkdir -p "$SRC"
    lock anyhow 1.0.80 serde 1.0.190
}

# lock <name> <version>... -> a Cargo.lock with those registry crates plus
# the workspace package itself (no source line: not a crate to fetch).
lock() {
    { echo 'version = 4'; echo; echo '[[package]]'; echo 'name = "rtool"'; echo 'version = "2.0.0"'
      while (( $# )); do
          printf '\n[[package]]\nname = "%s"\nversion = "%s"\nsource = "registry+https://github.com/rust-lang/crates.io-index"\nchecksum = "00"\n' "$1" "$2"
          shift 2
      done; } > "$SRC/Cargo.lock"
}

@test "--help explains why the extracted dir is needed" {
    run "$SCRIPTS/refresh-crates.sh" --help
    [ "$status" -eq 0 ]
    [[ "$output" == *"Needs the EXTRACTED source dir"* ]]
}

@test "UP TO DATE when CRATES matches the lock (the workspace crate is ignored)" {
    run "$SCRIPTS/refresh-crates.sh" --srcdir "$BATS_TEST_TMPDIR/src" "$EB"
    [ "$status" -eq 0 ]
    [[ "$output" == *"lock: 2 registry crate(s); CRATES: 2"* ]]
    [[ "${lines[-1]}" == "VERDICT: UP TO DATE"* ]]
}

@test "STALE lists added and changed crates and exits 3 without --apply" {
    lock anyhow 1.0.80 serde 1.0.200 seccompiler 0.5.0
    run "$SCRIPTS/refresh-crates.sh" --srcdir "$BATS_TEST_TMPDIR/src" "$EB"
    [ "$status" -eq 3 ]
    [[ "$output" == *"missing from CRATES (2)"*"seccompiler@0.5.0"*"serde@1.0.200"* ]]
    [[ "$output" == *"in CRATES but not in the lock (1)"*"serde@1.0.190"* ]]
    [[ "$output" == *"re-run with --apply"* ]]
}

@test "a git dependency whose commit the ebuild lacks is reported" {
    printf '\n[[package]]\nname = "pet"\nversion = "0.1.0"\nsource = "git+https://github.com/x/pet?rev=abc#5aad7164aaaabbbbccccdddd0000111122223333"\n' >> "$SRC/Cargo.lock"
    run "$SCRIPTS/refresh-crates.sh" --srcdir "$BATS_TEST_TMPDIR/src" "$EB"
    [ "$status" -eq 3 ]
    [[ "$output" == *"https://github.com/x/pet @ 5aad7164"* ]]
}

@test "--apply runs pycargoebuild -i on the ebuild with the lock's directory, then re-checks" {
    lock anyhow 1.0.80 serde 1.0.200
    # The stub rewrites CRATES the way pycargoebuild would and records its call.
    stub pycargoebuild \
        "printf '%s\n' \"\$@\" > '$BATS_TEST_TMPDIR/pce.args'" \
        "echo \"WGETRC=\$WGETRC\" >> '$BATS_TEST_TMPDIR/pce.args'" \
        "sed -i 's/serde@1.0.190/serde@1.0.200/' '$EB'"
    run "$SCRIPTS/refresh-crates.sh" --apply --srcdir "$BATS_TEST_TMPDIR/src" "$EB"
    [ "$status" -eq 0 ]
    [[ "${lines[-1]}" == *"pkgdev manifest"* ]]
    grep -qx -- '-i' "$BATS_TEST_TMPDIR/pce.args"
    grep -qx -- "$EB" "$BATS_TEST_TMPDIR/pce.args"
    grep -qx -- "$SRC" "$BATS_TEST_TMPDIR/pce.args"
    grep -q 'WGETRC=/' "$BATS_TEST_TMPDIR/pce.args"
}

@test "--apply without pycargoebuild degrades to instructions, exit 3" {
    lock anyhow 1.0.80 serde 1.0.200
    BENTOO_DEV_PYCARGOEBUILD=no-such-pycargoebuild \
        run "$SCRIPTS/refresh-crates.sh" --apply --srcdir "$BATS_TEST_TMPDIR/src" "$EB"
    [ "$status" -eq 3 ]
    [[ "$output" == *"pycargoebuild not found"* ]]
}

@test "downloads only the main tarball (GET) when no --srcdir is given" {
    tar -C "$BATS_TEST_TMPDIR/src" -czf "$BATS_TEST_TMPDIR/rtool-2.0.tar.gz" rtool-2.0
    printf '%s\n' "rtool-2.0.tar.gz https://example.org/rtool-2.0.tar.gz" \
        "anyhow-1.0.80.crate https://crates.io/api/v1/crates/anyhow/1.0.80/download" > "$BATS_TEST_TMPDIR/map"
    stub curl \
        "out=''; for a; do [[ \$prev == -o ]] && out=\$a; prev=\$a; done" \
        "echo \"\${@: -1}\" >> '$BATS_TEST_TMPDIR/curl.log'" \
        "cp '$BATS_TEST_TMPDIR/rtool-2.0.tar.gz' \"\$out\""
    BENTOO_DEV_FETCHMAP_FILE="$BATS_TEST_TMPDIR/map" run "$SCRIPTS/refresh-crates.sh" --distdir "$BATS_TEST_TMPDIR/dist" "$EB"
    [ "$status" -eq 0 ]
    [ "$(cat "$BATS_TEST_TMPDIR/curl.log")" = "https://example.org/rtool-2.0.tar.gz" ]
}

@test "Go: a vendor tarball missing a go.mod require is STALE" {
    GE="$OV/dev-go/gtool/gtool-1.1.ebuild"
    printf '# Copyright 2026\nEAPI=8\ninherit go-module\nSRC_URI="https://example.org/${P}.tar.gz https://example.org/${P}-vendor.tar.xz"\nSLOT="0"\n' > "$GE"
    g="$BATS_TEST_TMPDIR/gsrc/gtool-1.1"; mkdir -p "$g" "$BATS_TEST_TMPDIR/v/gtool-1.1/vendor" "$BATS_TEST_TMPDIR/dist"
    printf 'module example.org/gtool\n\ngo 1.22\n\nrequire (\n\tgolang.org/x/sys v0.20.0\n\tgolang.org/x/text v0.15.0 // indirect\n)\n' > "$g/go.mod"
    echo 'golang.org/x/sys v0.20.0 h1:x' > "$g/go.sum"
    printf '# golang.org/x/sys v0.19.0\n## explicit\n# golang.org/x/text v0.15.0\n' > "$BATS_TEST_TMPDIR/v/gtool-1.1/vendor/modules.txt"
    tar -C "$BATS_TEST_TMPDIR/v" -cJf "$BATS_TEST_TMPDIR/dist/gtool-1.1-vendor.tar.xz" gtool-1.1
    run "$SCRIPTS/refresh-crates.sh" --srcdir "$BATS_TEST_TMPDIR/gsrc" --distdir "$BATS_TEST_TMPDIR/dist" "$GE"
    [ "$status" -eq 3 ]
    [[ "$output" == *"golang.org/x/sys v0.20.0"* ]]
    [[ "${lines[-1]}" == "VERDICT: STALE"* ]]
}

@test "Go: no previous version and no local vendor tarball is UNKNOWN, not a pass" {
    GE="$OV/dev-go/gtool/gtool-1.1.ebuild"
    printf '# Copyright 2026\nEAPI=8\ninherit go-module\nSRC_URI="https://example.org/${P}-deps.tar.xz"\nSLOT="0"\n' > "$GE"
    g="$BATS_TEST_TMPDIR/gsrc/gtool-1.1"; mkdir -p "$g"
    echo 'golang.org/x/sys v0.20.0 h1:x' > "$g/go.sum"
    run "$SCRIPTS/refresh-crates.sh" --srcdir "$BATS_TEST_TMPDIR/gsrc" --distdir "$BATS_TEST_TMPDIR/none" "$GE"
    [ "$status" -eq 3 ]
    [[ "${lines[-1]}" == "VERDICT: UNKNOWN"* ]]
}

@test "an ebuild that is neither cargo nor go-module exits 2" {
    run "$SCRIPTS/refresh-crates.sh" "$OV/dev-util/foo/foo-1.0.ebuild"
    [ "$status" -eq 2 ]
}
