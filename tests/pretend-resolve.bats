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
        "  single) echo '[ebuild  N    #] dev-util/foo-1.0:0/34::testov  USE=\"python -doc\" PYTHON_SINGLE_TARGET=\"python3_15 -python3_12 -python3_13 -python3_14\" 0 KiB'; exit 0 ;;" \
        "  nogroup) echo '[ebuild  N    ] dev-util/foo-1.0::testov  USE=\"-doc\" 0 KiB'; exit 0 ;;" \
        "  masked) echo '[ebuild  N    ] dev-util/foo-1.0::testov  PYTHON_TARGETS=\"python3_14 (-python3_15)\" 0 KiB'; exit 0 ;;" \
        "  unmet) printf '%s\n' '!!! The ebuild selected to satisfy \"=dev-util/foo-1.0\" has unmet requirements.' '- dev-util/foo-1.0::testov USE=\"python\" PYTHON_SINGLE_TARGET=\"-python3_12 -python3_13 -python3_14\"' '  The following REQUIRED_USE flag constraints are unsatisfied:'; exit 1 ;;" \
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

@test "--target writes python_targets, PYTHON_SINGLE_TARGET and USE=python for every atom; NEEDS CHANGES exits 2 and lists them" {
    EMERGE_MODE=use run "$SCRIPTS/pretend-resolve.sh" --overlay "$OV" --target python3_15 dev-util/foo =dev-util/other-1.0
    [ "$status" -eq 2 ]
    [ "${lines[-1]}" = "VERDICT: NEEDS CHANGES (USE/keywords)" ]
    [[ "$output" == *">=dev-python/bar-2.0 python_targets_python3_15"* ]]
    grep -qx 'dev-util/foo python python_targets_python3_15' "$BATS_TEST_TMPDIR/seen/package.use/zz-bentoo-dev"
    grep -qx '=dev-util/other-1.0 python python_targets_python3_15' "$BATS_TEST_TMPDIR/seen/package.use/zz-bentoo-dev"
    grep -qx 'dev-util/foo PYTHON_SINGLE_TARGET: -\* python3_15' "$BATS_TEST_TMPDIR/seen/package.use/zz-bentoo-dev"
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

@test "--target: a python-single-r1 atom (PYTHON_SINGLE_TARGET) with the target RESOLVES" {
    # libopenshot shape: python-single-r1 behind USE=python. The old check read
    # only PYTHON_TARGETS and called it UNSUPPORTED.
    EMERGE_MODE=single run "$SCRIPTS/pretend-resolve.sh" --overlay "$OV" --target python3_15 =dev-util/foo-1.0
    [ "$status" -eq 0 ]
    [ "${lines[-1]}" = "VERDICT: RESOLVES" ]
    [[ "$output" != *UNSUPPORTED* ]]
    grep -qx '=dev-util/foo-1.0 python python_targets_python3_15' "$BATS_TEST_TMPDIR/seen/package.use/zz-bentoo-dev"
    grep -qx '=dev-util/foo-1.0 PYTHON_SINGLE_TARGET: -\* python3_15' "$BATS_TEST_TMPDIR/seen/package.use/zz-bentoo-dev"
}

@test "--target: no target group printed falls back to the ebuild's PYTHON_COMPAT" {
    sed -i '2a PYTHON_COMPAT=( python3_{12..15} )' "$OV/dev-util/foo/foo-1.0.ebuild"
    EMERGE_MODE=nogroup run "$SCRIPTS/pretend-resolve.sh" --overlay "$OV" --target python3_15 dev-util/foo
    [ "$status" -eq 0 ]
    [[ "$output" == *"its PYTHON_COMPAT lists it"* ]]
    [ "${lines[-1]}" = "VERDICT: RESOLVES" ]
    # Without the target in PYTHON_COMPAT the same output is UNSUPPORTED.
    sed -i 's/{12..15}/{12..14}/' "$OV/dev-util/foo/foo-1.0.ebuild"
    EMERGE_MODE=nogroup run "$SCRIPTS/pretend-resolve.sh" --overlay "$OV" --target python3_15 dev-util/foo
    [ "$status" -eq 1 ]
    [[ "$output" == *"UNSUPPORTED — python3_15 is not in the PYTHON_COMPAT of: dev-util/foo"* ]]
}

@test "--target: a single-target ebuild lacking the target fails REQUIRED_USE and is named UNSUPPORTED" {
    EMERGE_MODE=unmet run "$SCRIPTS/pretend-resolve.sh" --overlay "$OV" --target python3_15 =dev-util/foo-1.0
    [ "$status" -eq 1 ]
    [[ "$output" == *"UNSUPPORTED — python3_15 is not in the PYTHON_COMPAT of: =dev-util/foo-1.0"* ]]
    [ "${lines[-1]}" = "VERDICT: UNSATISFIABLE" ]
}

@test "--target: a target the profile masks is MASKED, not UNSUPPORTED" {
    EMERGE_MODE=masked run "$SCRIPTS/pretend-resolve.sh" --overlay "$OV" --target python3_15 dev-util/foo
    [ "$status" -eq 1 ]
    [[ "$output" == *"MASKED — python3_15 is in the PYTHON_COMPAT of dev-util/foo"* ]]
    [[ "$output" != *UNSUPPORTED* ]]
}
