#!/usr/bin/env bats
# scripts/python-compat.sh: brace expansion of PYTHON_COMPAT without eval.

setup() {
    S="$BATS_TEST_DIRNAME/../scripts/python-compat.sh"
    OV="$BATS_TEST_TMPDIR/ov"
    mkdir -p "$OV/dev-python/a" "$OV/dev-python/b" "$OV/dev-python/c" "$OV/dev-util/d"
}

eb() {  # eb <path> <PYTHON_COMPAT line or "">
    { echo 'EAPI=8'; [[ -n "$2" ]] && echo "$2"; echo 'SLOT="0"'; } > "$1"
}

@test "--help documents --missing and --latest" {
    run "$S" --help
    [ "$status" -eq 0 ]
    [[ "$output" == *"--missing"* && "$output" == *"--latest"* ]]
}

@test "ranges, lists and combined groups expand like bash does" {
    eb "$OV/dev-python/a/a-1.ebuild" 'PYTHON_COMPAT=( python3_{12..15} pypy3_{11..12} python3_{14..15}{t,} )'
    run "$S" "$OV/dev-python/a/a-1.ebuild"
    [ "$output" = "$OV/dev-python/a/a-1.ebuild python3_12 python3_13 python3_14 python3_15 pypy3_11 pypy3_12 python3_14t python3_14 python3_15t python3_15" ]
    # Same answer as bash itself, computed here on trusted text only.
    want=$(echo python3_{12..15} pypy3_{11..12} python3_{14..15}{t,})
    [ "${output#* }" = "$want" ]
}

@test "a multi-line PYTHON_COMPAT and a plain list are read" {
    printf 'EAPI=8\nPYTHON_COMPAT=(\n\tpython3_13\n\tpython3_{14,15}\n)\n' > "$OV/dev-python/b/b-1.ebuild"
    run "$S" "$OV/dev-python/b/b-1.ebuild"
    [ "${output#* }" = "python3_13 python3_14 python3_15" ]
}

@test "--missing: a brace range that covers the target is NOT a candidate" {
    eb "$OV/dev-python/a/a-1.ebuild" 'PYTHON_COMPAT=( python3_{12..15} )'
    eb "$OV/dev-python/b/b-1.ebuild" 'PYTHON_COMPAT=( python3_{12..14} )'
    eb "$OV/dev-util/d/d-1.ebuild" ''
    run "$S" --missing python3_15 "$OV"
    [ "$status" -eq 0 ]
    [ "$output" = "$OV/dev-python/b/b-1.ebuild" ]
    # python3_15t is not python3_15, and the reverse.
    eb "$OV/dev-python/c/c-1.ebuild" 'PYTHON_COMPAT=( python3_15t )'
    run "$S" --missing python3_15 "$OV/dev-python/c/c-1.ebuild"
    [ "$output" = "$OV/dev-python/c/c-1.ebuild" ]
}

@test "--latest keeps the highest non-live version per package" {
    eb "$OV/dev-python/a/a-1.9.ebuild" 'PYTHON_COMPAT=( python3_13 )'
    eb "$OV/dev-python/a/a-1.10.ebuild" 'PYTHON_COMPAT=( python3_14 )'
    eb "$OV/dev-python/a/a-9999.ebuild" 'PYTHON_COMPAT=( python3_14 )'
    run "$S" --latest --missing python3_15 "$OV"
    [ "$output" = "$OV/dev-python/a/a-1.10.ebuild" ]
}

@test "the ebuild text is never executed" {
    eb "$OV/dev-python/a/a-1.ebuild" 'PYTHON_COMPAT=( python3_13 $(touch '"$BATS_TEST_TMPDIR"'/pwned) `touch x` )'
    run "$S" "$OV/dev-python/a/a-1.ebuild"
    [ ! -e "$BATS_TEST_TMPDIR/pwned" ]
    [ "${output#* }" = "python3_13" ]
}
