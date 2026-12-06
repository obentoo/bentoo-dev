#!/usr/bin/env bats
# Structural checks on evals/: valid JSON, unique names, every case has a
# subject (skill/hook/monitor/script) and assertions, and every script or
# reference an eval names exists.

setup() {
    command -v jq >/dev/null || skip "jq not installed"
    E="$BATS_TEST_DIRNAME/../evals/evals.json"
    T="$BATS_TEST_DIRNAME/../evals/trigger-queries.json"
}

@test "evals.json: unique names, a subject and non-empty assertions" {
    [ "$(jq '[.[].name] | length' "$E")" = "$(jq '[.[].name] | unique | length' "$E")" ]
    [ "$(jq '[.[] | select((.skill // .hook // .monitor // .script) == null)] | length' "$E")" = 0 ]
    [ "$(jq '[.[] | select((.assertions | length) == 0)] | length' "$E")" = 0 ]
}

@test "evals.json: every script case names a script that exists" {
    for s in $(jq -r '.[] | .script // empty' "$E") $(jq -r '.[] | .hook // empty' "$E"); do
        [ -x "$BATS_TEST_DIRNAME/../scripts/$s.sh" ] || { echo "missing scripts/$s.sh"; false; }
    done
}

@test "trigger-queries.json: every skill intent has a reference" {
    for i in $(jq -r 'keys[] | select(. != "global_should_not_trigger")' "$T"); do
        [ -f "$BATS_TEST_DIRNAME/../skills/bentoo/references/$i.md" ] || { echo "no reference for $i"; false; }
    done
}
