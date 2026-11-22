#!/usr/bin/env bats
# Behavioural tests for the plugin's hooks, run against a throwaway
# thin-manifests overlay. Most cases replay commands taken from real bentoo
# sessions where the 0.3.0 hooks misfired. Run: bats tests/

setup_file() {
    export SCRIPTS="$BATS_TEST_DIRNAME/../scripts"
    export OV="$BATS_FILE_TMPDIR/overlay"
    mkdir -p "$OV/metadata" "$OV/profiles" "$OV/dev-util/foo" "$OV/dev-util/solo" "$OV/eclass"
    printf 'masters = gentoo\nthin-manifests = true\n' > "$OV/metadata/layout.conf"
    echo test-overlay > "$OV/profiles/repo_name"
    cat > "$OV/dev-util/foo/foo-1.0.ebuild" <<'EOF'
# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

DESCRIPTION="test"
HOMEPAGE="https://example.org"
SRC_URI="https://example.org/${P}.tar.gz"

LICENSE="MIT"
SLOT="0"
KEYWORDS="~amd64"
RDEPEND="dev-libs/a"
EOF
    echo 'DIST foo-1.0.tar.gz 1 BLAKE2B aa SHA512 bb' > "$OV/dev-util/foo/Manifest"
    cp "$OV/dev-util/foo/foo-1.0.ebuild" "$OV/dev-util/foo/foo-0.9.ebuild"
    cp "$OV/dev-util/foo/foo-1.0.ebuild" "$OV/dev-util/solo/solo-1.0.ebuild"
    touch "$OV/dev-util/foo/metadata.xml" "$OV/dev-util/solo/metadata.xml"
    touch -d '1 hour ago' "$OV"/dev-util/*/*.ebuild
    # Ages the fixture's ctime past the freshness window used below.
    sleep 2
}

setup() {
    export CLAUDE_PLUGIN_DATA="$BATS_TEST_TMPDIR/data"
    export BENTOO_DEV_FRESH_SECS=1
    # The ask reasons are localized; pin English so assertions are stable.
    unset LANGUAGE LC_ALL LC_MESSAGES
    export LANG=C
    mkdir -p "$CLAUDE_PLUGIN_DATA"
}

# bash_payload <command> [session] [agent] [cwd]
bash_payload() {
    jq -n --arg c "$1" --arg s "${2:-S1}" --arg a "${3:-}" --arg cwd "${4:-$PWD}" \
        '{hook_event_name:"PostToolUse", session_id:$s, cwd:$cwd, tool_input:{command:$c}}
         + (if $a == "" then {} else {agent_id:$a} end)'
}
# stop_payload [session] [agent]
stop_payload() {
    jq -n --arg s "${1:-S1}" --arg a "${2:-}" \
        '{session_id:$s} + (if $a == "" then {} else {agent_id:$a, hook_event_name:"SubagentStop"} end)'
}
# rm_payload <command> [cwd]
rm_payload() {
    jq -n --arg c "$1" --arg cwd "${2:-$PWD}" '{tool_input:{command:$c}, cwd:$cwd}'
}

# ------------------------------------------------------------ Manifest gate --

@test "bump via cp: reminder fires and Stop blocks" {
    cd "$OV/dev-util/foo"
    cp foo-1.0.ebuild foo-1.1.ebuild
    run "$SCRIPTS/manifest-reminder.sh" <<<"$(bash_payload 'cp foo-1.0.ebuild foo-1.1.ebuild')"
    [[ "$output" == *"regenerate Manifest for foo "* ]]
    [[ "$output" == *"$OV/dev-util/foo/foo-1.1.ebuild manifest"* ]]
    [[ "$output" != *"foo-1.0.ebuild manifest"* ]]

    run "$SCRIPTS/manifest-stale-check.sh" <<<"$(stop_payload S1)"
    [[ "$output" == *'"decision": "block"'* ]]
    [[ "$output" == *"foo/foo-1.1.ebuild"* ]]
    rm -f foo-1.1.ebuild
}

@test "Stop passes once the Manifest carries the new version" {
    cd "$OV/dev-util/foo"
    cp foo-1.0.ebuild foo-1.2.ebuild
    "$SCRIPTS/manifest-reminder.sh" <<<"$(bash_payload 'cp foo-1.0.ebuild foo-1.2.ebuild')" >/dev/null
    echo 'DIST foo-1.2.tar.gz 1 BLAKE2B aa SHA512 bb' >> Manifest
    run "$SCRIPTS/manifest-stale-check.sh" <<<"$(stop_payload S1)"
    [ -z "$output" ]
    [ ! -e "$CLAUDE_PLUGIN_DATA/touched-ebuilds.S1" ]
    rm -f foo-1.2.ebuild
    sed -i '/foo-1.2/d' Manifest
}

@test "another session's bump does not block this session" {
    cd "$OV/dev-util/foo"
    cp foo-1.0.ebuild foo-1.3.ebuild
    "$SCRIPTS/manifest-reminder.sh" <<<"$(bash_payload 'cp foo-1.0.ebuild foo-1.3.ebuild' OTHER)" >/dev/null
    run "$SCRIPTS/manifest-stale-check.sh" <<<"$(stop_payload S1)"
    [ -z "$output" ]
    run "$SCRIPTS/manifest-stale-check.sh" <<<"$(stop_payload OTHER)"
    [[ "$output" == *"foo-1.3.ebuild"* ]]
    rm -f foo-1.3.ebuild
}

@test "a subagent's in-progress bump blocks its SubagentStop, not the main Stop" {
    cd "$OV/dev-util/foo"
    cp foo-1.0.ebuild foo-1.4.ebuild
    "$SCRIPTS/manifest-reminder.sh" <<<"$(bash_payload 'cp foo-1.0.ebuild foo-1.4.ebuild' S1 AG1)" >/dev/null
    run "$SCRIPTS/manifest-stale-check.sh" <<<"$(stop_payload S1)"
    [ -z "$output" ]
    run "$SCRIPTS/manifest-stale-check.sh" <<<"$(stop_payload S1 AG1)"
    [[ "$output" == *"foo-1.4.ebuild"* ]]
    rm -f foo-1.4.ebuild
}

@test "thin-manifests: a dependency edit is neither reminded nor blocked" {
    eb="$OV/dev-util/foo/foo-1.0.ebuild"
    sed -i 's|dev-libs/a|dev-libs/b|' "$eb"
    run "$SCRIPTS/manifest-reminder.sh" <<<"$(jq -n --arg f "$eb" '{session_id:"S1", tool_input:{file_path:$f}}')"
    [ -z "$output" ]
    run "$SCRIPTS/manifest-stale-check.sh" <<<"$(stop_payload S1)"
    [ -z "$output" ]
}

@test "sed -n on an unchanged ebuild is not linted nor reminded" {
    cd "$OV/dev-util/foo"
    touch -d '1 hour ago' foo-1.0.ebuild
    sleep 2
    run "$SCRIPTS/quick-lint.sh" <<<"$(bash_payload 'sed -n 1,5p foo-1.0.ebuild')"
    [ -z "$output" ]
    run "$SCRIPTS/manifest-reminder.sh" <<<"$(bash_payload 'sed -n 1,5p foo-1.0.ebuild')"
    [ -z "$output" ]
}

@test "Stop outside any overlay exits silently" {
    cd "$BATS_TEST_TMPDIR"
    run "$SCRIPTS/manifest-stale-check.sh" <<<"$(stop_payload S1)"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "Stop honours the loop guard" {
    echo "$OV/dev-util/foo/foo-9.ebuild" > "$CLAUDE_PLUGIN_DATA/touched-ebuilds.S1"
    run "$SCRIPTS/manifest-stale-check.sh" <<<'{"session_id":"S1","stop_hook_active":true}'
    [ -z "$output" ]
}

@test "loose ebuilds outside an overlay (templates) are ignored" {
    mkdir -p "$BATS_TEST_TMPDIR/assets/templates"
    t="$BATS_TEST_TMPDIR/assets/templates/x.ebuild"
    printf 'SRC_URI="a"\n' > "$t"
    run "$SCRIPTS/manifest-reminder.sh" <<<"$(jq -n --arg f "$t" '{session_id:"S1", tool_input:{file_path:$f}}')"
    [ -z "$output" ]
    run "$SCRIPTS/manifest-stale-check.sh" <<<"$(stop_payload S1)"
    [ -z "$output" ]
}

@test "a package written without metadata.xml blocks the Stop" {
    mkdir -p "$OV/dev-util/newpkg"
    cd "$OV/dev-util/newpkg"
    cp "$OV/dev-util/foo/foo-1.0.ebuild" newpkg-1.0.ebuild
    echo 'DIST newpkg-1.0.tar.gz 1 BLAKE2B aa SHA512 bb' > Manifest
    "$SCRIPTS/manifest-reminder.sh" <<<"$(bash_payload 'cp ../foo/foo-1.0.ebuild newpkg-1.0.ebuild')" >/dev/null
    run "$SCRIPTS/manifest-stale-check.sh" <<<"$(stop_payload S1)"
    [[ "$output" == *"dev-util/newpkg: no metadata.xml"* ]]
    touch metadata.xml
    run "$SCRIPTS/manifest-stale-check.sh" <<<"$(stop_payload S1)"
    [ -z "$output" ]
    rm -rf "$OV/dev-util/newpkg"
}

@test "hooks.json: SubagentStop runs the gate for every agent; no writer agents ship" {
    h="$BATS_TEST_DIRNAME/../hooks/hooks.json"
    [ "$(jq -r '.hooks.SubagentStop[0].matcher // "none"' "$h")" = none ]
    [[ "$(jq -r '.hooks.SubagentStop[0].hooks[0].command' "$h")" == *manifest-stale-check.sh ]]
    [ "$(ls "$BATS_TEST_DIRNAME/../agents")" = qa-checker.md ]
    ! grep -rqE '^effort:' "$BATS_TEST_DIRNAME/../agents" "$BATS_TEST_DIRNAME/../skills"
}

@test "hooks.json: each file tool is gated by an if-rule of its own name" {
    # Verified live: an `if` rule matches only its own tool — `Edit(*.ebuild)`
    # under a `Write|Edit` matcher let every new ebuild created by Write pass
    # without lint or Manifest reminder.
    h="$BATS_TEST_DIRNAME/../hooks/hooks.json"
    [ "$(jq -r '[.hooks.PostToolUse[] | select(.matcher=="Write") | .hooks[].if] | unique | .[]' "$h")" = 'Write(*.ebuild)' ]
    [ "$(jq -r '[.hooks.PostToolUse[] | select(.matcher=="Edit") | .hooks[].if] | unique | .[]' "$h")" = 'Edit(*.ebuild)' ]
    [ "$(jq '[.hooks.PostToolUse[] | select(.matcher=="Write|Edit")] | length' "$h")" -eq 0 ]
}

@test "SessionEnd drops this session's touched sets only" {
    touch "$CLAUDE_PLUGIN_DATA/touched-ebuilds.S1" "$CLAUDE_PLUGIN_DATA/touched-ebuilds.S1.AG1" \
          "$CLAUDE_PLUGIN_DATA/touched-ebuilds.OTHER"
    "$SCRIPTS/cleanup-cache.sh" <<<'{"session_id":"S1"}'
    [ ! -e "$CLAUDE_PLUGIN_DATA/touched-ebuilds.S1" ]
    [ ! -e "$CLAUDE_PLUGIN_DATA/touched-ebuilds.S1.AG1" ]
    [ -e "$CLAUDE_PLUGIN_DATA/touched-ebuilds.OTHER" ]
}

# ------------------------------------------------------------ safety-rm ------

@test "safety-rm: commands that only mention an ebuild are allowed" {
    cd "$OV/dev-util/solo"
    touch /tmp/zed-gen.ebuild
    for c in \
        'rm -rf /var/tmp/portage-x; ebuild solo-1.0.ebuild clean install' \
        'rm -f .installed && rm -rf image && ebuild ./solo-1.0.ebuild clean install' \
        'diff solo-1.0.ebuild /tmp/other.ebuild; rm -f /tmp/junk' \
        'ls *.ebuild && rm -f /tmp/x' \
        'rm -f /tmp/zed-gen.ebuild'; do
        run "$SCRIPTS/safety-rm-check.sh" <<<"$(rm_payload "$c")"
        [ -z "$output" ] || { echo "unexpected ask for: $c -> $output"; false; }
    done
    rm -f /tmp/zed-gen.ebuild
}

@test "safety-rm: cp new && git rm old in one command is allowed" {
    cd "$OV/dev-util/solo"
    run "$SCRIPTS/safety-rm-check.sh" <<<"$(rm_payload 'cp solo-1.0.ebuild solo-1.1.ebuild && git rm solo-1.0.ebuild')"
    [ -z "$output" ]
}

@test "safety-rm: removing an old version beside a newer one is allowed" {
    run "$SCRIPTS/safety-rm-check.sh" <<<"$(rm_payload 'git rm foo-0.9.ebuild' "$OV/dev-util/foo")"
    [ -z "$output" ]
}

@test "safety-rm: removing the last ebuild asks (cd and git -C resolved)" {
    run "$SCRIPTS/safety-rm-check.sh" <<<"$(rm_payload "cd $OV/dev-util/solo && git rm solo-1.0.ebuild" /)"
    [[ "$output" == *'"permissionDecision": "ask"'* ]]
    [[ "$output" == *"dev-util/solo would be left with no ebuild"* ]]
    run "$SCRIPTS/safety-rm-check.sh" <<<"$(rm_payload "git -C $OV rm dev-util/solo/solo-1.0.ebuild" /)"
    [[ "$output" == *'"permissionDecision": "ask"'* ]]
}

@test "safety-rm: recursive rm of an overlay package asks" {
    run "$SCRIPTS/safety-rm-check.sh" <<<"$(rm_payload "rm -rf dev-util/solo" "$OV")"
    [[ "$output" == *'"permissionDecision": "ask"'* ]]
}

# ------------------------------------------------------------ quick-lint -----

@test "quick-lint: eclass *_src_prepare satisfies the eapply_user rule" {
    eb="$BATS_TEST_TMPDIR/x-1.ebuild"
    printf '# Copyright 2026\nEAPI=8\nSLOT="0"\nLICENSE="MIT"\nsrc_prepare() {\n\tsed -i "/a/,/^}/ d" f || die\n}\n' > "$eb"
    run "$SCRIPTS/quick-lint.sh" "$eb"
    [[ "$output" == *"src_prepare() overridden"* ]]
    printf '# Copyright 2026\nEAPI=8\nSLOT="0"\nLICENSE="MIT"\nsrc_prepare() {\n\tsed -i "/a/,/^}/ d" f || die\n\tcmake_src_prepare\n}\n' > "$eb"
    run "$SCRIPTS/quick-lint.sh" "$eb"
    [[ "$output" != *"src_prepare() overridden"* ]]
}

@test "quick-lint: SLOT/LICENSE set by an inherited eclass are not missing" {
    repo="$BATS_TEST_TMPDIR/gentoo"
    mkdir -p "$repo/eclass"
    printf 'inherit base-x\n' > "$repo/eclass/qt6-x.eclass"
    printf ': "${SLOT:=0}"\nLICENSE="MIT"\n' > "$repo/eclass/base-x.eclass"
    eb="$BATS_TEST_TMPDIR/y-1.ebuild"
    printf '# Copyright 2026\nEAPI=8\ninherit qt6-x\n' > "$eb"
    BENTOO_DEV_GENTOO_REPO="$repo" run "$SCRIPTS/quick-lint.sh" "$eb"
    [[ "$output" != *"Missing SLOT"* && "$output" != *"Missing LICENSE"* ]]
    printf '# Copyright 2026\nEAPI=8\ninherit nothing-here\n' > "$eb"
    BENTOO_DEV_GENTOO_REPO="$repo" run "$SCRIPTS/quick-lint.sh" "$eb"
    [[ "$output" == *"Missing SLOT"* ]]
}

@test "quick-lint: indented KEYWORDS in a live ebuild outside a PV branch" {
    eb="$BATS_TEST_TMPDIR/z-9999.ebuild"
    printf '# Copyright 2026\nEAPI=8\nSLOT="0"\nLICENSE="MIT"\n  KEYWORDS="~amd64"\n' > "$eb"
    run "$SCRIPTS/quick-lint.sh" "$eb"
    [[ "$output" == *"sets KEYWORDS outside"* ]]
    printf '# Copyright 2026\nEAPI=8\nSLOT="0"\nLICENSE="MIT"\nif [[ ${PV} == 9999 ]]; then\n\tinherit git-r3\nelse\n\tKEYWORDS="~amd64"\nfi\n' > "$eb"
    run "$SCRIPTS/quick-lint.sh" "$eb"
    [[ "$output" != *"KEYWORDS"* ]]
}

# ------------------------------------------------------------ pkgcheck -------

@test "pkgcheck monitor: one baseline line, then only new findings" {
    bin="$BATS_TEST_TMPDIR/bin"
    mkdir -p "$bin"
    cat > "$bin/pkgcheck" <<EOF
#!/usr/bin/env bash
n=\$(cat "$BATS_TEST_TMPDIR/calls" 2>/dev/null || echo 0)
echo \$((n + 1)) > "$BATS_TEST_TMPDIR/calls"
for i in \$(seq 1 50); do echo "cat/pkg\$i: MasterPackageClobbered: x"; done
(( n >= 1 )) && echo "cat/new:1.0 UnknownLicense: y"
exit 1
EOF
    chmod +x "$bin/pkgcheck"
    jq -n --arg r "$OV" '{root:$r}' > "$CLAUDE_PLUGIN_DATA/overlay.json"
    PATH="$bin:$PATH" BENTOO_DEV_PKGCHECK_INTERVAL=1 \
        run timeout 3.5 "$SCRIPTS/monitor-pkgcheck.sh"
    [ "$(grep -c 'baseline: 50 pre-existing' <<<"$output")" -eq 1 ]
    [ "$(grep -c 'NEW cat/new:1.0 UnknownLicense' <<<"$output")" -eq 1 ]
    [ "$(grep -c 'NEW cat/pkg' <<<"$output")" -eq 0 ]
}
