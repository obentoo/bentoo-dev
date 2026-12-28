#!/usr/bin/env bats
# Behavioural tests for the plugin's hooks, run against a throwaway
# thin-manifests overlay. Most cases replay commands taken from real bentoo
# sessions where the 0.3.0 hooks misfired. Run: bats tests/

setup_file() {
    export SCRIPTS="$BATS_TEST_DIRNAME/../scripts"
    export OV="$BATS_FILE_TMPDIR/overlay"
    # A stub pkgdev on PATH makes the suggested Manifest command deterministic.
    mkdir -p "$BATS_FILE_TMPDIR/bin"
    printf '#!/bin/sh\nexit 0\n' > "$BATS_FILE_TMPDIR/bin/pkgdev"
    chmod +x "$BATS_FILE_TMPDIR/bin/pkgdev"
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
    export PATH="$BATS_FILE_TMPDIR/bin:$PATH"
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
    [[ "$output" == *"no DIST entry for foo "* ]]
    [[ "$output" == *"cd $OV && pkgdev manifest dev-util/foo"* ]]
    [[ "$output" != *"foo-1.0.ebuild"* ]]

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

# media-gfx/imagemagick, 2026-12-27: upstream spells 7.1.2.39 as 7.1.2-39, so
# the gate blocked every turn although the Manifest was complete.
@test "a distfile that spells the version its own way is matched by its real name" {
    command -v portageq >/dev/null || skip "needs Portage to expand SRC_URI"
    cd "$OV/dev-util/foo"
    sed -e 's|^SRC_URI=.*|MY_P="Foo-$(ver_rs 3 -)"\nSRC_URI="https://example.org/${MY_P}.tar.xz verify? ( https://example.org/${MY_P}.tar.xz.asc )"\nIUSE="verify"|' \
        foo-1.0.ebuild > foo-7.1.2.39.ebuild
    cp Manifest "$BATS_TEST_TMPDIR/Manifest"
    echo 'DIST Foo-7.1.2-39.tar.xz 1 BLAKE2B aa SHA512 bb' >> Manifest
    touch -d '1 minute ago' Manifest
    payload=$(bash_payload 'cp foo-1.0.ebuild foo-7.1.2.39.ebuild')

    run "$SCRIPTS/manifest-reminder.sh" <<<"$payload"
    [[ "$output" == *"no DIST entry for foo "* ]]   # the .asc is still missing

    echo 'DIST Foo-7.1.2-39.tar.xz.asc 1 BLAKE2B aa SHA512 bb' >> Manifest
    touch -d '1 minute ago' Manifest
    run "$SCRIPTS/manifest-reminder.sh" <<<"$payload"
    [ -z "$output" ]
    run "$SCRIPTS/manifest-stale-check.sh" <<<"$(stop_payload S1)"
    [ -z "$output" ]

    # A file the user downloads by hand has a name and no address.
    sed -i -e '/^MY_P=/d' -e 's|^SRC_URI=.*|SRC_URI="Foo-7.1.2-39.tar.xz"|' foo-7.1.2.39.ebuild
    run "$SCRIPTS/manifest-reminder.sh" <<<"$payload"
    [ -z "$output" ]
    rm -f foo-7.1.2.39.ebuild
    cp "$BATS_TEST_TMPDIR/Manifest" Manifest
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

# Replays from the 234 mined sessions: the reminder fired 1,030 times, ~13 of
# them justified. Each case below is one of the false-positive shapes.
fresh_bump() {   # a just-written foo-1.5 with no DIST entry
    cd "$OV/dev-util/foo"
    cp foo-1.0.ebuild foo-1.5.ebuild
}

@test "reminder: read-only sed -n on a freshly written ebuild stays silent" {
    fresh_bump
    run "$SCRIPTS/manifest-reminder.sh" <<<"$(bash_payload 'sed -n 1,20p foo-1.5.ebuild; sed -n 45,50p foo-1.5.ebuild')"
    [ -z "$output" ]
    rm -f foo-1.5.ebuild
}

@test "reminder: a compound command that only reads the ebuild stays silent" {
    fresh_bump
    run "$SCRIPTS/manifest-reminder.sh" <<<"$(bash_payload 'grep -n SRC_URI foo-1.5.ebuild && cp /tmp/a /tmp/b; mv /tmp/c /tmp/d')"
    [ -z "$output" ]
    run "$SCRIPTS/manifest-reminder.sh" <<<"$(bash_payload 'cp foo-1.5.ebuild /tmp/review-copy.txt')"
    [ -z "$output" ]
    rm -f foo-1.5.ebuild
}

@test "reminder: sed -i, a redirect, git mv and a \$var target all count as writes" {
    fresh_bump
    for c in \
        "cd $OV/dev-util/foo && sed -i 's/a/b/' foo-1.5.ebuild" \
        "e=$OV/dev-util/foo/foo-1.5.ebuild; sed -Ei 's/a/b/' \$e" \
        "cat > foo-1.5.ebuild <<'EOF'" \
        "printf x >>foo-1.5.ebuild"; do
        touch foo-1.5.ebuild
        run "$SCRIPTS/manifest-reminder.sh" <<<"$(bash_payload "$c" S1 '' "$OV/dev-util/foo")"
        [[ "$output" == *"pkgdev manifest dev-util/foo"* ]] || { echo "no reminder for: $c"; false; }
    done
    run "$SCRIPTS/manifest-reminder.sh" <<<"$(bash_payload 'git mv foo-1.5.ebuild foo-1.6.ebuild' S1 '' "$OV/dev-util/foo")"
    [ -z "$output" ]   # nothing moved yet: foo-1.6 does not exist
    mv foo-1.5.ebuild foo-1.6.ebuild
    run "$SCRIPTS/manifest-reminder.sh" <<<"$(bash_payload 'git mv foo-1.5.ebuild foo-1.6.ebuild' S1 '' "$OV/dev-util/foo")"
    [[ "$output" == *"pkgdev manifest dev-util/foo"* ]]
    rm -f foo-1.5.ebuild foo-1.6.ebuild
}

edit_payload() {  # edit_payload <file> <old> <new>
    jq -n --arg f "$1" --arg o "$2" --arg n "$3" \
        '{session_id:"S1", tool_name:"Edit", tool_input:{file_path:$f, old_string:$o, new_string:$n}}'
}

@test "reminder: an Edit that does not touch SRC_URI or its variables stays silent" {
    fresh_bump
    run "$SCRIPTS/manifest-reminder.sh" <<<"$(edit_payload "$PWD/foo-1.5.ebuild" 'RDEPEND="dev-libs/a"' 'RDEPEND="dev-libs/b"')"
    [ -z "$output" ]
    run "$SCRIPTS/manifest-stale-check.sh" <<<"$(stop_payload S1)"
    [ -z "$output" ]
    rm -f foo-1.5.ebuild
}

@test "reminder: an Edit of SRC_URI, a URL or a variable SRC_URI expands fires" {
    fresh_bump
    sed -i 's|^SRC_URI=.*|MY_PV="${PV/./_}"\nSRC_URI="https://example.org/foo-${MY_PV}.tar.gz"|' foo-1.5.ebuild
    run "$SCRIPTS/manifest-reminder.sh" <<<"$(edit_payload "$PWD/foo-1.5.ebuild" 'SRC_URI="a"' 'SRC_URI="b"')"
    [[ "$output" == *"no DIST entry for foo"* ]]
    run "$SCRIPTS/manifest-reminder.sh" <<<"$(edit_payload "$PWD/foo-1.5.ebuild" 'MY_PV="${PV}"' 'MY_PV="${PV/./_}"')"
    [[ "$output" == *"no DIST entry for foo"* ]]
    run "$SCRIPTS/manifest-reminder.sh" <<<"$(edit_payload "$PWD/foo-1.5.ebuild" '	serde@1.0.1' '	serde@1.0.2')"
    [[ "$output" == *"no DIST entry for foo"* ]]
    rm -f foo-1.5.ebuild
}

@test "reminder: an ebuild with an empty SRC_URI owes no Manifest" {
    mkdir -p "$OV/virtual/empty"
    printf '# Copyright 2026\nEAPI=8\nSRC_URI=""\nSLOT="0"\n' > "$OV/virtual/empty/empty-1.ebuild"
    run "$SCRIPTS/manifest-reminder.sh" <<<"$(jq -n --arg f "$OV/virtual/empty/empty-1.ebuild" '{session_id:"S1", tool_name:"Write", tool_input:{file_path:$f}}')"
    [ -z "$output" ]
    rm -rf "$OV/virtual"
}

# Mined: the Stop gate blocked 14 times on other sessions' `worktrees/…` and
# `.drafts/` packages. Only this thread's writes are checked now.
@test "Stop ignores another session's incomplete package in a sibling worktree" {
    wt="$BATS_TEST_TMPDIR/worktrees/ov2"
    mkdir -p "$wt/metadata" "$wt/dev-util/half"
    cp "$OV/metadata/layout.conf" "$wt/metadata/"
    cp "$OV/dev-util/foo/foo-1.0.ebuild" "$wt/dev-util/half/half-1.0.ebuild"
    "$SCRIPTS/manifest-reminder.sh" <<<"$(jq -n --arg f "$wt/dev-util/half/half-1.0.ebuild" \
        '{session_id:"OTHER", tool_name:"Write", tool_input:{file_path:$f}}')" >/dev/null
    cd "$wt"
    run "$SCRIPTS/manifest-stale-check.sh" <<<"$(stop_payload S1)"
    [ -z "$output" ]
    run "$SCRIPTS/manifest-stale-check.sh" <<<"$(stop_payload OTHER)"
    [[ "$output" == *"half-1.0.ebuild"* ]]
}

@test "Stop ignores .drafts/ ebuilds even when this session wrote them" {
    mkdir -p "$OV/.drafts/dev-util/draft"
    d="$OV/.drafts/dev-util/draft/draft-1.0.ebuild"
    cp "$OV/dev-util/foo/foo-1.0.ebuild" "$d"
    run "$SCRIPTS/manifest-reminder.sh" <<<"$(jq -n --arg f "$d" '{session_id:"S1", tool_name:"Write", tool_input:{file_path:$f}}')"
    [ -z "$output" ]
    run "$SCRIPTS/manifest-stale-check.sh" <<<"$(stop_payload S1)"
    [ -z "$output" ]
    rm -rf "$OV/.drafts"
}

@test "Stop does not scan the tree: an untracked incomplete package nobody here wrote passes" {
    mkdir -p "$OV/dev-util/orphan"
    cp "$OV/dev-util/foo/foo-1.0.ebuild" "$OV/dev-util/orphan/orphan-1.0.ebuild"
    cd "$OV"
    run "$SCRIPTS/manifest-stale-check.sh" <<<"$(stop_payload S1)"
    [ -z "$output" ]
    rm -rf "$OV/dev-util/orphan"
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
    run grep -rqE '^effort:' "$BATS_TEST_DIRNAME/../agents" "$BATS_TEST_DIRNAME/../skills"
    [ "$status" -ne 0 ]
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

# Mined: 144 asks, ~49 on `rm -rf` of temp dirs and ~46 on a deliberate
# single-version `git rm`. Only emptying a package should prompt.
@test "safety-rm: rm -rf of temp and build dirs is allowed" {
    pt="$BATS_TEST_TMPDIR/portage-tmp/dev-util/foo-1.0/build-info"
    mkdir -p "$pt" "$BATS_TEST_TMPDIR/py315/moz/t"
    : > "$pt/foo-1.0.ebuild"
    for c in \
        "rm -rf $BATS_TEST_TMPDIR/py315/moz/t && mkdir -p $BATS_TEST_TMPDIR/py315/moz/t" \
        "rm -rf $BATS_TEST_TMPDIR/portage-tmp/dev-util/foo-1.0" \
        "PORTAGE_TMPDIR=/var/tmp/x rm -rf \"\$PORTAGE_TMPDIR\"; ebuild foo.ebuild clean" \
        "rm -rf $OV/dev-util/foo/files"; do
        run "$SCRIPTS/safety-rm-check.sh" <<<"$(rm_payload "$c" "$OV")"
        [ -z "$output" ] || { echo "unexpected ask for: $c -> $output"; false; }
    done
}

@test "safety-rm: git rm of one old version with a DIST line is allowed" {
    echo 'DIST foo-0.9.tar.gz 1 BLAKE2B aa SHA512 bb' >> "$OV/dev-util/foo/Manifest"
    run "$SCRIPTS/safety-rm-check.sh" <<<"$(rm_payload 'git rm dev-util/foo/foo-0.9.ebuild' "$OV")"
    [ -z "$output" ]
    sed -i '/foo-0.9/d' "$OV/dev-util/foo/Manifest"
}

@test "safety-rm: a glob that leaves a newer version is allowed, one that empties asks" {
    run "$SCRIPTS/safety-rm-check.sh" <<<"$(rm_payload 'rm foo-0.*.ebuild' "$OV/dev-util/foo")"
    [ -z "$output" ]
    run "$SCRIPTS/safety-rm-check.sh" <<<"$(rm_payload 'rm -f solo-*.ebuild' "$OV/dev-util/solo")"
    [[ "$output" == *"dev-util/solo would be left with no ebuild"* ]]
}

@test "safety-rm: git rm -r of a whole package asks" {
    run "$SCRIPTS/safety-rm-check.sh" <<<"$(rm_payload 'git rm -r dev-util/solo' "$OV")"
    [[ "$output" == *'"permissionDecision": "ask"'* ]]
}

@test "safety-rm: rm -rf of a clean git overlay checkout is allowed, a dirty one asks" {
    command -v git >/dev/null || skip "git not installed"
    wt="$BATS_TEST_TMPDIR/ov-wt"
    cp -r "$OV" "$wt"
    git -C "$wt" init -q
    # "Clean" without a commit (no identity needed): ignore everything.
    echo '*' > "$wt/.git/info/exclude"
    run "$SCRIPTS/safety-rm-check.sh" <<<"$(rm_payload "rm -rf $wt" /)"
    [ -z "$output" ]
    : > "$wt/.git/info/exclude"
    run "$SCRIPTS/safety-rm-check.sh" <<<"$(rm_payload "rm -rf $wt" /)"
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

# One test per false-positive shape from the mined sessions: 168 false
# "missing eapply_user", 117 false missing SLOT/LICENSE.
lint_src_prepare() {  # lint_src_prepare <body-lines...> -> output of quick-lint
    local eb="$BATS_TEST_TMPDIR/p-1.ebuild"
    { printf '# Copyright 2026\nEAPI=8\nSLOT="0"\nLICENSE="MIT"\nsrc_prepare() {\n'
      printf '\t%s\n' "$@"; printf '}\n'; } > "$eb"
    "$SCRIPTS/quick-lint.sh" "$eb"
}

@test "quick-lint: cmake_src_prepare satisfies eapply_user" {
    run lint_src_prepare 'sed -i -e "s/a/b/" CMakeLists.txt || die' 'cmake_src_prepare'
    [[ "$output" != *"src_prepare() overridden"* ]]
}

@test "quick-lint: distutils-r1_src_prepare (hyphenated eclass) satisfies eapply_user" {
    run lint_src_prepare 'distutils-r1_src_prepare' 'rm -r tests || die'
    [[ "$output" != *"src_prepare() overridden"* ]]
}

@test "quick-lint: xdg_src_prepare / default / eapply_user all satisfy it" {
    for call in xdg_src_prepare default eapply_user; do
        run lint_src_prepare "$call"
        [[ "$output" != *"src_prepare() overridden"* ]] || { echo "$call flagged"; false; }
    done
}

@test "quick-lint: a src_prepare with only eapply still fails" {
    run lint_src_prepare 'eapply "${FILESDIR}"/fix.patch'
    [[ "$output" == *"src_prepare() overridden"* ]]
}

kernel_repo() {  # a fixture ::gentoo with kernel-build -> kernel-install
    repo="$BATS_TEST_TMPDIR/gentoo"
    mkdir -p "$repo/eclass"
    printf 'inherit branding multiprocessing\ninherit toolchain-funcs kernel-install\n' > "$repo/eclass/kernel-build.eclass"
    printf 'inherit dist-kernel-utils\nSLOT="${PV}"\nLICENSE="GPL-2"\n' > "$repo/eclass/kernel-install.eclass"
}

@test "quick-lint: SLOT and LICENSE from kernel-build (via kernel-install) are not missing" {
    kernel_repo
    eb="$BATS_TEST_TMPDIR/k-6.18.ebuild"
    printf '# Copyright 2026\nEAPI=8\ninherit kernel-build toolchain-funcs\nKEYWORDS="~amd64"\n' > "$eb"
    BENTOO_DEV_GENTOO_REPO="$repo" run "$SCRIPTS/quick-lint.sh" "$eb"
    [[ "$output" != *"Missing SLOT"* && "$output" != *"Missing LICENSE"* ]]
}

@test "quick-lint: SLOT set inside an if branch is not missing" {
    eb="$BATS_TEST_TMPDIR/c-1.ebuild"
    printf '# Copyright 2026\nEAPI=8\nLICENSE="MIT"\nif [[ ${PV} == 9999 ]]; then\n\tSLOT="live"\nelse\n\tSLOT="0/${PV}"\nfi\n' > "$eb"
    run "$SCRIPTS/quick-lint.sh" "$eb"
    [[ "$output" != *"Missing SLOT"* ]]
}

@test "quick-lint: SLOT after && and LICENSE+= are not missing" {
    eb="$BATS_TEST_TMPDIR/d-1.ebuild"
    printf '# Copyright 2026\nEAPI=8\n[[ ${PV} == *9999 ]] && SLOT="live" || SLOT="0"\nLICENSE+=" MIT"\n' > "$eb"
    run "$SCRIPTS/quick-lint.sh" "$eb"
    [[ "$output" != *"Missing SLOT"* && "$output" != *"Missing LICENSE"* ]]
    printf '# Copyright 2026\nEAPI=8\nMY_SLOT="0"\n' > "$eb"
    BENTOO_DEV_GENTOO_REPO="$BATS_TEST_TMPDIR/none" run "$SCRIPTS/quick-lint.sh" "$eb"
    [[ "$output" == *"Missing SLOT"* ]]
}

# Coupled packages: one of a ${PV}-pinned pair bumped alone (mesa_clc
# published without mesa, a library without its bindings).
@test "quick-lint: warns when a ~cat/pkg-\${PV} partner is missing at that version" {
    mkdir -p "$OV/media-libs/mesa" "$OV/media-libs/mesa_clc"
    printf '# Copyright 2026\nEAPI=8\nSLOT="0"\nLICENSE="MIT"\nBDEPEND="~media-libs/mesa_clc-${PV}"\nRDEPEND="=dev-libs/bind-${PV}*"\n' \
        > "$OV/media-libs/mesa/mesa-26.1.0.ebuild"
    : > "$OV/media-libs/mesa_clc/mesa_clc-26.0.0.ebuild"
    repo="$BATS_TEST_TMPDIR/gentoo"; mkdir -p "$repo/dev-libs/bind"
    : > "$repo/dev-libs/bind/bind-26.1.0-r1.ebuild"
    BENTOO_DEV_GENTOO_REPO="$repo" run "$SCRIPTS/quick-lint.sh" "$OV/media-libs/mesa/mesa-26.1.0.ebuild"
    [[ "$output" == *"Pinned partner ~media-libs/mesa_clc-\${PV} has no mesa_clc-26.1.0 in this overlay"* ]]
    [[ "$output" != *"dev-libs/bind"* ]]     # ::gentoo has it (as -r1)
    : > "$OV/media-libs/mesa_clc/mesa_clc-26.1.0.ebuild"
    BENTOO_DEV_GENTOO_REPO="$repo" run "$SCRIPTS/quick-lint.sh" "$OV/media-libs/mesa/mesa-26.1.0.ebuild"
    [[ "$output" != *"Pinned partner"* ]]
    rm -rf "$OV/media-libs"
}

@test "quick-lint: a pinned partner absent everywhere warns; a live ebuild is exempt" {
    mkdir -p "$OV/dev-python/bindings"
    printf '# Copyright 2026\nEAPI=8\nSLOT="0"\nLICENSE="MIT"\nRDEPEND="=dev-libs/core-${PV}*"\n' \
        > "$OV/dev-python/bindings/bindings-3.0.ebuild"
    BENTOO_DEV_GENTOO_REPO="$BATS_TEST_TMPDIR/none" run "$SCRIPTS/quick-lint.sh" "$OV/dev-python/bindings/bindings-3.0.ebuild"
    [[ "$output" == *"exists neither in this overlay nor in ::gentoo at 3.0"* ]]
    cp "$OV/dev-python/bindings/bindings-3.0.ebuild" "$OV/dev-python/bindings/bindings-9999.ebuild"
    BENTOO_DEV_GENTOO_REPO="$BATS_TEST_TMPDIR/none" run "$SCRIPTS/quick-lint.sh" "$OV/dev-python/bindings/bindings-9999.ebuild"
    [[ "$output" != *"Pinned partner"* ]]
    rm -rf "$OV/dev-python"
}

@test "quick-lint: an any-of group of pinned partners needs only one alternative" {
    mkdir -p "$OV/virtual/dist-kernel" "$OV/sys-kernel/my-kernel"
    eb="$OV/virtual/dist-kernel/dist-kernel-7.3.5.ebuild"
    printf '# Copyright 2026\nEAPI=8\nSLOT="0"\nRDEPEND="\n\t|| (\n\t\t~sys-kernel/gentoo-kernel-${PV}\n\t\t~sys-kernel/my-kernel-${PV}\n\t)\n"\n' > "$eb"
    BENTOO_DEV_GENTOO_REPO="$BATS_TEST_TMPDIR/none" run "$SCRIPTS/quick-lint.sh" "$eb"
    [[ "$output" == *"Pinned any-of group ( ~sys-kernel/gentoo-kernel-\${PV} ~sys-kernel/my-kernel-\${PV} ): no alternative exists at 7.3.5"* ]]
    : > "$OV/sys-kernel/my-kernel/my-kernel-7.3.5.ebuild"
    BENTOO_DEV_GENTOO_REPO="$BATS_TEST_TMPDIR/none" run "$SCRIPTS/quick-lint.sh" "$eb"
    [[ "$output" != *"Pinned"* ]]
    # An alternative the linter cannot judge (${PV%_p*}) satisfies the group.
    rm "$OV/sys-kernel/my-kernel/my-kernel-7.3.5.ebuild"
    sed -i 's|~sys-kernel/my-kernel-${PV}|~sys-kernel/my-kernel-${PV%_p*}|' "$eb"
    BENTOO_DEV_GENTOO_REPO="$BATS_TEST_TMPDIR/none" run "$SCRIPTS/quick-lint.sh" "$eb"
    [[ "$output" != *"Pinned"* ]]
    rm -rf "$OV/virtual" "$OV/sys-kernel"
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
    PATH="$bin:$PATH" BENTOO_DEV_PKGCHECK_INTERVAL=1 BENTOO_DEV_PKGCHECK_WATCH=true \
        run timeout 3.5 "$SCRIPTS/monitor-pkgcheck.sh"
    [ "$(grep -c 'baseline: 50 pre-existing' <<<"$output")" -eq 1 ]
    [ "$(grep -c 'NEW cat/new:1.0 UnknownLicense' <<<"$output")" -eq 1 ]
    [ "$(grep -c 'NEW cat/pkg' <<<"$output")" -eq 0 ]
}

@test "pkgcheck monitor: off by default; on via the settings.json userConfig" {
    bin="$BATS_TEST_TMPDIR/bin"
    mkdir -p "$bin" "$BATS_TEST_TMPDIR/cfg"
    printf '#!/bin/sh\necho called >> "%s/calls"\n' "$BATS_TEST_TMPDIR" > "$bin/pkgcheck"
    chmod +x "$bin/pkgcheck"
    jq -n --arg r "$OV" '{root:$r}' > "$CLAUDE_PLUGIN_DATA/overlay.json"
    PATH="$bin:$PATH" CLAUDE_CONFIG_DIR="$BATS_TEST_TMPDIR/cfg" \
        run timeout 3 "$SCRIPTS/monitor-pkgcheck.sh"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    [ ! -e "$BATS_TEST_TMPDIR/calls" ]
    echo '{"pluginConfigs":{"bentoo-dev@bentoo-dev":{"options":{"pkgcheck_watch":true}}}}' \
        > "$BATS_TEST_TMPDIR/cfg/settings.json"
    PATH="$bin:$PATH" CLAUDE_CONFIG_DIR="$BATS_TEST_TMPDIR/cfg" BENTOO_DEV_PKGCHECK_INTERVAL=1 \
        run timeout 2.5 "$SCRIPTS/monitor-pkgcheck.sh"
    [ -e "$BATS_TEST_TMPDIR/calls" ]
}

@test "pkgcheck monitor: a writable checkout is scanned through a mirror, never in place" {
    bin="$BATS_TEST_TMPDIR/bin"
    mkdir -p "$bin"
    # A pkgcheck that does what the real one does: writes md5-cache where it runs.
    cat > "$bin/pkgcheck" <<EOF
#!/usr/bin/env bash
pwd > "$BATS_TEST_TMPDIR/scanned-in"
mkdir -p metadata/md5-cache/dev-util && echo x > metadata/md5-cache/dev-util/foo-1.0
EOF
    chmod +x "$bin/pkgcheck"
    jq -n --arg r "$OV" '{root:$r}' > "$CLAUDE_PLUGIN_DATA/overlay.json"
    PATH="$bin:$PATH" BENTOO_DEV_PKGCHECK_WATCH=1 BENTOO_DEV_PKGCHECK_INTERVAL=1 \
        run timeout 2.5 "$SCRIPTS/monitor-pkgcheck.sh"
    [ "$(cat "$BATS_TEST_TMPDIR/scanned-in")" = "$CLAUDE_PLUGIN_DATA/pkgcheck-mirror" ]
    [ ! -e "$OV/metadata/md5-cache" ]
    [ -f "$CLAUDE_PLUGIN_DATA/pkgcheck-mirror/dev-util/foo/foo-1.0.ebuild" ]
}

@test "manifest-failure-diagnose: reacts to pkgdev manifest as well as ebuild … manifest" {
    for c in 'cd /o && pkgdev manifest dev-util/foo' 'ebuild /o/dev-util/foo/foo-1.ebuild manifest'; do
        run "$SCRIPTS/manifest-failure-diagnose.sh" \
            <<<"$(jq -n --arg c "$c" '{tool_input:{command:$c}, error:"!!! Couldn'"'"'t download foo: 404 Not Found"}')"
        [[ "$output" == *"manifest-failure"*"4xx"* ]] || { echo "no diagnosis for: $c"; false; }
    done
    run "$SCRIPTS/manifest-failure-diagnose.sh" <<<'{"tool_input":{"command":"pkgdev commit"},"error":"404"}'
    [ -z "$output" ]
}
