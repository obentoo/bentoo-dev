#!/usr/bin/env bats
# scripts/render-template.sh: empty userConfig maintainer values.

setup() {
    ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
    T="$ROOT/assets/templates/metadata.xml"
    unset CLAUDE_PLUGIN_OPTION_MAINTAINER_EMAIL CLAUDE_PLUGIN_OPTION_MAINTAINER_NAME \
          CLAUDE_PLUGIN_OPTION_MAINTAINER_TYPE MAINTAINER_EMAIL MAINTAINER_NAME MAINTAINER_TYPE
}

@test "empty maintainer email: no <maintainer> block, a maintainer-needed comment" {
    run bash "$ROOT/scripts/render-template.sh" "$T" --env
    [ "$status" -eq 0 ]
    [[ "$output" == *"<!-- maintainer-needed -->"* ]]
    [[ "$output" != *"<maintainer type="* ]]
    [[ "$output" != *"@@MAINTAINER"* ]]
    [[ "$output" == *"no maintainer"* ]]   # stderr note for the caller
}

@test "type nobody also writes maintainer-needed" {
    run bash "$ROOT/scripts/render-template.sh" "$T" MAINTAINER_EMAIL=a@b.c MAINTAINER_TYPE=nobody
    [[ "$output" == *"<!-- maintainer-needed -->"* ]]
    [[ "$output" != *"a@b.c"* ]]
}

@test "an email without a name keeps the block and drops <name>" {
    CLAUDE_PLUGIN_OPTION_MAINTAINER_EMAIL=dev@example.org run bash "$ROOT/scripts/render-template.sh" "$T" --env
    [[ "$output" == *'<maintainer type="person">'* ]]
    [[ "$output" == *"<email>dev@example.org</email>"* ]]
    run grep -cP "^\t\t<name>" <<<"$output"
    [ "$output" = 0 ]
}

@test "the manifest ships no personal maintainer defaults" {
    command -v jq >/dev/null || skip "jq not installed"
    m="$ROOT/.claude-plugin/plugin.json"
    [ "$(jq -r '.userConfig.maintainer_email.default' "$m")" = "" ]
    [ "$(jq -r '.userConfig.maintainer_name.default' "$m")" = "" ]
    [ "$(jq -r '.userConfig.pkgcheck_watch.default' "$m")" = "false" ]
}
