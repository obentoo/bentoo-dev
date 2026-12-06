#!/usr/bin/env bats
# scripts/pretend-resolve.sh with emerge and portageq stubbed.

load helpers

setup() {
    OV="$BATS_TEST_TMPDIR/checkout"
    mk_overlay "$OV" testov
    stub_bin
    fake_etc_portage
    stub_portageq testov /var/db/repos/testov
    # The stub copies the private config it was given, then prints the output
    # selected by EMERGE_MODE (the three shapes real emerge produces).
    stub emerge \
        "cp -r \"\$PORTAGE_CONFIGROOT/etc/portage\" '$BATS_TEST_TMPDIR/seen'" \
        "printf '%s\n' \"\$@\" > '$BATS_TEST_TMPDIR/emerge.args'" \
        "case \"\${EMERGE_MODE:-ok}\" in" \
        "  ok) echo '[ebuild  N    ] dev-util/foo-1.0::testov'; exit 0 ;;" \
        "  tgt) echo '[ebuild   R    ] dev-util/foo-1.0::testov  PYTHON_TARGETS=\"python3_15 -python3_13 -python3_14\" 0 KiB'; exit 0 ;;" \
        "  notgt) echo '[ebuild   R    ] dev-util/foo-1.0::testov  PYTHON_TARGETS=\"-python3_13 python3_14\" 0 KiB'; exit 0 ;;" \
        "  use) printf '%s\n' 'The following USE changes are necessary to proceed:' ' (see \"package.use\" in the portage(5) man page for more details)' '# required by dev-util/foo-1.0::testov' '>=dev-python/bar-2.0 python_targets_python3_15' ''; exit 0 ;;" \
        "  bad) printf '%s\n' 'emerge: there are no ebuilds built with USE flags to satisfy \"dev-python/baz[python_targets_python3_15(-)]\".' '(dependency required by \"dev-util/foo-1.0::testov\" [ebuild])'; exit 1 ;;" \
        "esac"
}

@test "--help documents the three verdicts" {
    run "$SCRIPTS/pretend-resolve.sh" --help
    [ "$status" -eq 0 ]
    [[ "$output" == *"RESOLVES"* && "$output" == *"NEEDS CHANGES"* && "$output" == *"UNSATISFIABLE"* ]]
}

@test "RESOLVES: exit 0, pretend only, the checkout is the repo" {
    cd "$OV/dev-util/foo"
    run "$SCRIPTS/pretend-resolve.sh" dev-util/foo
    [ "$status" -eq 0 ]
    [ "${lines[-1]}" = "VERDICT: RESOLVES" ]
    grep -qx -- '--pretend' "$BATS_TEST_TMPDIR/emerge.args"
    grep -qx "location = $OV" "$BATS_TEST_TMPDIR/seen/repos.conf"
}

@test "--target writes python_targets for every atom; NEEDS CHANGES exits 2 and lists them" {
    EMERGE_MODE=use run "$SCRIPTS/pretend-resolve.sh" --overlay "$OV" --target python3_15 dev-util/foo =dev-util/other-1.0
    [ "$status" -eq 2 ]
    [ "${lines[-1]}" = "VERDICT: NEEDS CHANGES (USE/keywords)" ]
    [[ "$output" == *">=dev-python/bar-2.0 python_targets_python3_15"* ]]
    grep -qx 'dev-util/foo python_targets_python3_15' "$BATS_TEST_TMPDIR/seen/package.use/zz-bentoo-dev"
    grep -qx '=dev-util/other-1.0 python_targets_python3_15' "$BATS_TEST_TMPDIR/seen/package.use/zz-bentoo-dev"
    [ -e "$BATS_TEST_TMPDIR/seen/package.use/system" ]
}

@test "UNSATISFIABLE exits 1 and quotes emerge's reason" {
    EMERGE_MODE=bad run "$SCRIPTS/pretend-resolve.sh" --overlay "$OV" --target python3_15 dev-util/foo
    [ "$status" -eq 1 ]
    [ "${lines[-1]}" = "VERDICT: UNSATISFIABLE" ]
    [[ "$output" == *'dev-python/baz[python_targets_python3_15(-)]'* ]]
}

@test "extra emerge args after -- are passed through; a bad --target is refused" {
    run "$SCRIPTS/pretend-resolve.sh" --overlay "$OV" dev-util/foo -- --nodeps
    grep -qx -- '--nodeps' "$BATS_TEST_TMPDIR/emerge.args"
    run "$SCRIPTS/pretend-resolve.sh" --target 3.15 dev-util/foo
    [ "$status" -eq 1 ]
}

@test "--target: an atom whose PYTHON_COMPAT lacks the target is UNSUPPORTED, not a silent pass" {
    EMERGE_MODE=notgt run "$SCRIPTS/pretend-resolve.sh" --overlay "$OV" --target python3_15 '>=dev-util/foo-1.0'
    [ "$status" -eq 1 ]
    [[ "$output" == *"UNSUPPORTED — python3_15 is not in the PYTHON_COMPAT of: >=dev-util/foo-1.0"* ]]
    EMERGE_MODE=tgt run "$SCRIPTS/pretend-resolve.sh" --overlay "$OV" --target python3_15 dev-util/foo
    [ "$status" -eq 0 ]
    [ "${lines[-1]}" = "VERDICT: RESOLVES" ]
}
