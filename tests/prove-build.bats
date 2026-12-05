#!/usr/bin/env bats
# scripts/prove-build.sh and the private config root behind it
# (scripts/lib/portage-root.sh), with ebuild(1) and portageq stubbed.

load helpers

setup() {
    OV="$BATS_TEST_TMPDIR/checkout"
    mk_overlay "$OV" testov
    stub_bin
    fake_etc_portage
    stub_portageq testov /var/db/repos/testov
    EB="$OV/dev-util/foo/foo-1.0.ebuild"
    # A stub ebuild(1): records its environment and config root, prints the
    # real phase markers up to the requested phase, fails if FAIL_AT matches.
    stub ebuild \
        "echo \"\$PORTAGE_CONFIGROOT\" > '$BATS_TEST_TMPDIR/configroot'" \
        "printf '%s\n' \"\$@\" > '$BATS_TEST_TMPDIR/ebuild.args'" \
        "until=\"\${@: -1}\"" \
        "for ph in unpack prepare configure compile install; do" \
        "  [[ \"\$ph\" == \"\${FAIL_AT:-}\" ]] && { echo \" * ERROR: dev-util/foo-1.0::testov failed (\$ph phase):\"; exit 1; }" \
        "  case \$ph in unpack) echo '>>> Source unpacked in /x';; prepare) echo '>>> Source prepared.';;" \
        "    configure) echo '>>> Source configured.';; compile) echo '>>> Source compiled.';;" \
        "    install) echo '>>> Completed installing dev-util/foo-1.0 into /x/image';; esac" \
        "  [[ \"\$ph\" == \"\$until\" ]] && exit 0" \
        "done"
    export BENTOO_DEV_WORKDIR="$BATS_TEST_TMPDIR/work"
}

@test "--help documents the phases and the verdict" {
    run "$SCRIPTS/prove-build.sh" --help
    [ "$status" -eq 0 ]
    [[ "$output" == *"--until=unpack|prepare|configure|compile|install"* ]]
    [[ "$output" == *"STOPPED AT <phase> — not merged"* ]]
}

@test "PASS at compile says it stopped there, was not merged, and skipped src_install" {
    run "$SCRIPTS/prove-build.sh" "$EB"
    [ "$status" -eq 0 ]
    [[ "${lines[-1]}" == "VERDICT: PASS — STOPPED AT compile — not merged (src_install not run"* ]]
    [ "$(sed -n 2,3p "$BATS_TEST_TMPDIR/ebuild.args" | paste -sd' ')" = "clean compile" ]
}

@test "--until=install and --until=unpack" {
    run "$SCRIPTS/prove-build.sh" "$EB" --until=install
    [[ "${lines[-1]}" == "VERDICT: PASS — STOPPED AT install — not merged" ]]
    run "$SCRIPTS/prove-build.sh" "$EB" --until unpack
    [[ "${lines[-1]}" == "VERDICT: PASS — STOPPED AT unpack — not merged"* ]]
}

@test "a failing phase is named, with the last completed one, and the status propagates" {
    FAIL_AT=configure run "$SCRIPTS/prove-build.sh" "$EB" --until=install
    [ "$status" -eq 1 ]
    [[ "${lines[-1]}" == "VERDICT: FAIL in configure (last completed: prepare) — not merged" ]]
}

@test "private config root: unprivileged make.conf, real files, checkout repos.conf" {
    run "$SCRIPTS/prove-build.sh" "$EB" --keep
    cr=$(cat "$BATS_TEST_TMPDIR/configroot")
    [ -f "$cr/etc/portage/make.conf" ] && [ ! -L "$cr/etc/portage/make.conf" ]
    [ -f "$cr/etc/portage/repos.conf" ] && [ ! -L "$cr/etc/portage/repos.conf" ]
    grep -q "^source $BENTOO_DEV_ETC_PORTAGE/make.conf" "$cr/etc/portage/make.conf"
    grep -q -- '-userpriv -usersandbox -userfetch -usersync unprivileged' "$cr/etc/portage/make.conf"
    grep -q "^PORTAGE_INST_UID=\"$(id -u)\"" "$cr/etc/portage/make.conf"
    grep -q "^PORTAGE_TMPDIR=\"$BATS_TEST_TMPDIR/work/" "$cr/etc/portage/make.conf"
    grep -qx "location = $OV" "$cr/etc/portage/repos.conf"
    [ -L "$cr/etc/portage/package.use" ]
}

@test "--path goes into the private bashrc, guarded against repeats" {
    run "$SCRIPTS/prove-build.sh" "$EB" --path /opt/newer-gn/bin --keep
    cr=$(cat "$BATS_TEST_TMPDIR/configroot")
    grep -qF 'PATH="/opt/newer-gn/bin:${PATH}"' "$cr/etc/portage/bashrc"
    grep -qF '*":/opt/newer-gn/bin:"*' "$cr/etc/portage/bashrc"
    grep -q "^source $BENTOO_DEV_ETC_PORTAGE/bashrc" "$cr/etc/portage/bashrc"
}

@test "--use adds a package.use entry and keeps the system ones" {
    run "$SCRIPTS/prove-build.sh" "$EB" --use "-gui wayland" --keep
    cr=$(cat "$BATS_TEST_TMPDIR/configroot")
    [ -d "$cr/etc/portage/package.use" ] && [ ! -L "$cr/etc/portage/package.use" ]
    [ "$(cat "$cr/etc/portage/package.use/zz-bentoo-dev")" = "dev-util/foo -gui wayland" ]
    [ "$(cat "$cr/etc/portage/package.use/system")" = "dev-libs/a bar" ]
}

@test "a system profile inside the registered repo is moved into the checkout" {
    reg="$BATS_TEST_TMPDIR/registered"
    mkdir -p "$reg/profiles/default/linux" "$OV/profiles/default/linux"
    stub_portageq testov "$reg"
    ln -sfn "$reg/profiles/default/linux" "$BENTOO_DEV_ETC_PORTAGE/make.profile"
    run "$SCRIPTS/prove-build.sh" "$EB" --keep
    cr=$(cat "$BATS_TEST_TMPDIR/configroot")
    [ "$(readlink "$cr/etc/portage/make.profile")" = "$OV/profiles/default/linux" ]
}

@test "--dry-run builds the root but runs nothing" {
    run "$SCRIPTS/prove-build.sh" "$EB" --dry-run
    [ "$status" -eq 0 ]
    [[ "$output" == *"dry run — would run: PORTAGE_CONFIGROOT="*"clean compile"* ]]
    [ ! -e "$BATS_TEST_TMPDIR/ebuild.args" ]
}

@test "refuses an ebuild outside an overlay and a bad phase" {
    printf 'EAPI=8\n' > "$BATS_TEST_TMPDIR/loose-1.ebuild"
    run "$SCRIPTS/prove-build.sh" "$BATS_TEST_TMPDIR/loose-1.ebuild"
    [ "$status" -eq 1 ]
    run "$SCRIPTS/prove-build.sh" "$EB" --until=merge
    [ "$status" -eq 1 ]
    [[ "$output" == *"--until must be"* ]]
}
