#!/usr/bin/env bash
# Shared helpers for bentoo-dev hook scripts. Sourced, never executed.
#
# Why this exists: Write/Edit hook payloads carry `tool_input.file_path`, but a
# Bash payload only carries `tool_input.command`. Hooks matched on
# `Bash(cp|mv|sed …)` that read only `file_path` silently no-op — which is what
# happened to the bump procedure, whose Step 2 is literally
# `cp old.ebuild new.ebuild`. These helpers resolve targets from either shape.

# hook_json_field <payload> <jq-filter> <fallback-key>
# Extracts a string field. Uses jq when available; otherwise falls back to a
# regex that handles the flat, unescaped case only (best effort, as before).
hook_json_field() {
    local payload="$1" filter="$2" key="$3"
    if command -v jq >/dev/null 2>&1; then
        printf '%s' "$payload" | jq -r "$filter" 2>/dev/null
        return 0
    fi
    printf '%s' "$payload" \
        | grep -oE "\"${key}\"[[:space:]]*:[[:space:]]*\"[^\"]+\"" \
        | head -1 \
        | sed -E "s/.*\"${key}\"[[:space:]]*:[[:space:]]*\"([^\"]+)\".*/\1/"
}

# hook_event_name <payload> [default]
hook_event_name() {
    local payload="$1" default="${2:-PostToolUse}" ev
    ev=$(hook_json_field "$payload" '.hook_event_name // empty' 'hook_event_name')
    printf '%s' "${ev:-$default}"
}

# hook_ebuild_targets <payload>
# Prints one existing *.ebuild path per line, deduplicated.
#
# LIMITATION: command parsing tokenises on whitespace and cannot resolve
# quoting, `$()`, or globs. It is a guard rail, not a parser — same contract as
# safety-rm-check.sh.
hook_ebuild_targets() {
    local payload="$1" fp cmd tok
    local -a toks=()

    fp=$(hook_json_field "$payload" \
        '.tool_input.file_path // .tool_input.path // .file_path // .path // empty' \
        'file_path')
    if [[ -n "$fp" ]]; then
        [[ "$fp" == *.ebuild && -f "$fp" ]] && readlink -f -- "$fp"
        return 0
    fi

    cmd=$(hook_json_field "$payload" '.tool_input.command // empty' 'command')
    [[ -z "$cmd" ]] && return 0

    # Only file-shuffling commands can create or alter an ebuild without Write/Edit.
    grep -qE '(^|[[:space:];&|(])(cp|mv|sed|install|tee)([[:space:]]|$)' <<<"$cmd" || return 0

    cmd="${cmd//$'\n'/ }"
    read -ra toks <<<"$cmd"
    local now
    now=$(date +%s)
    for tok in "${toks[@]}"; do
        [[ "$tok" == -* ]] && continue
        tok="${tok%\"}"; tok="${tok#\"}"
        tok="${tok%\'}"; tok="${tok#\'}"
        [[ "$tok" == *.ebuild ]] || continue
        [[ -f "$tok" ]] || continue
        # Only files this command actually changed. Without it, `sed -n 1,40p
        # foo.ebuild` and the *source* of `cp old.ebuild new.ebuild` were linted
        # and "reminded" too, injecting context for files nobody wrote. ctime,
        # not mtime: `mv` keeps the mtime but a rename still bumps the ctime.
        (( now - $(stat -c %Z -- "$tok" 2>/dev/null || echo 0) <= ${BENTOO_DEV_FRESH_SECS:-15} )) || continue
        # Absolute, so the package name and the suggested `ebuild … manifest`
        # do not depend on the cwd (a relative path reported the package as ".").
        readlink -f -- "$tok"
    done | awk '!seen[$0]++'
}

# hook_overlay_root <ebuild>
# Prints the overlay root (<root>/<cat>/<pkg>/<file>.ebuild) when it holds
# metadata/layout.conf; returns 1 for loose ebuilds such as plugin templates.
hook_overlay_root() {
    local root
    root=$(dirname -- "$(dirname -- "$(dirname -- "$(readlink -f -- "$1")")")")
    [[ -f "$root/metadata/layout.conf" ]] || return 1
    printf '%s\n' "$root"
}

# hook_is_thin <overlay-root>
hook_is_thin() {
    grep -qE '^[[:space:]]*thin-manifests[[:space:]]*=[[:space:]]*true' \
        "$1/metadata/layout.conf" 2>/dev/null
}

# hook_manifest_needs_regen <ebuild> <thin:0|1>
# Returns 0 when an `ebuild <path> manifest` run is still owed for <ebuild>.
#
# Under thin-manifests the Manifest carries DIST lines only, so "ebuild newer
# than Manifest" says nothing: every dependency edit trips it, and a bump
# (`cp foo-1.0.ebuild foo-1.1.ebuild`) is indistinguishable from that edit. What
# a bump actually leaves behind is a Manifest with no distfile for the new
# version, so that is what is checked: the commit hash the ebuild pins, or
# failing that its ${PV} (also with `.` spelled `_` / `-`), must appear on a
# DIST line. Heuristic, biased towards silence: a distfile name that encodes
# neither is not flagged.
hook_manifest_needs_regen() {
    local eb="$1" thin="$2" dir mf pv base dist h
    local -a hashes=()
    grep -q '^[[:space:]]*SRC_URI' "$eb" 2>/dev/null || return 1
    dir=$(dirname -- "$eb")
    mf="$dir/Manifest"
    [[ -f "$mf" ]] || return 0
    [[ "$mf" -nt "$eb" ]] && return 1
    (( thin )) || return 0

    pv=$(basename -- "$eb" .ebuild)
    pv="${pv#"$(basename -- "$dir")"-}"
    pv="${pv%-r[0-9]*}"
    [[ "$pv" == *9999* ]] && return 1

    dist=$(grep '^DIST ' "$mf" 2>/dev/null | cut -d' ' -f2) || true
    [[ -n "$dist" ]] || return 0

    grep -qF -e "$pv" -e "${pv//./_}" -e "${pv//./-}" <<<"$dist" && return 1

    mapfile -t hashes < <(grep -E '^[[:space:]]*[A-Z_]*(COMMIT|SHA|HASH|REV)[A-Z_]*=' "$eb" \
        | grep -oE '\b[0-9a-f]{7,40}\b' || true)
    for h in ${hashes[@]+"${hashes[@]}"}; do
        grep -qF -- "${h:0:7}" <<<"$dist" && return 1
    done
    # A snapshot pins a commit: neither its PV nor its commit on a DIST line is
    # exactly what a bump that skipped `ebuild manifest` looks like.
    (( ${#hashes[@]} > 0 )) && return 0

    # Release ebuilds often rename the suffix upstream (4.8_alpha7 -> 4.8-dev7,
    # 153.0.4_p1 -> 153.0.4-1); fall back to the version before the suffix.
    base="${pv%%_*}"
    grep -qF -e "$base" -e "${base//./_}" <<<"$dist" && return 1
    return 0
}

# hook_touched_file <payload>
# The touched-ebuild set for the thread that produced <payload>: one file per
# session, and one per subagent inside it. ${CLAUDE_PLUGIN_DATA} is shared by
# every concurrent session, so an unkeyed set made one session's Stop hook
# block on another session's half-written package — and the main thread's Stop
# block on packages a subagent was still writing. Prints nothing when there is
# no data dir or no session id.
hook_touched_file() {
    local payload="$1" sid aid
    [[ -n "${CLAUDE_PLUGIN_DATA:-}" ]] || return 0
    sid=$(hook_json_field "$payload" '.session_id // empty' 'session_id')
    [[ -n "$sid" ]] || return 0
    aid=$(hook_json_field "$payload" '.agent_id // empty' 'agent_id')
    printf '%s/touched-ebuilds.%s%s\n' "$CLAUDE_PLUGIN_DATA" "${sid//[^A-Za-z0-9_-]/}" \
        "${aid:+.${aid//[^A-Za-z0-9_-]/}}"
}

# hook_record_touched <touched-file> <ebuild>...
# Appends to the thread's touched-ebuild set, which the Stop / SubagentStop
# hook re-checks. That replaces a per-turn walk of the whole overlay with a
# check of exactly the files this thread wrote.
hook_record_touched() {
    local file="$1" eb
    shift
    [[ -n "$file" ]] || return 0
    mkdir -p "$(dirname -- "$file")"
    for eb in "$@"; do readlink -f -- "$eb"; done >> "$file"
}

# hook_emit_context <event> <message>
hook_emit_context() {
    local event="$1" msg="$2" esc
    if command -v jq >/dev/null 2>&1; then
        jq -Rn --arg e "$event" --arg c "$msg" \
            '{hookSpecificOutput:{hookEventName:$e, additionalContext:$c}}'
    else
        esc=${msg//\\/\\\\}
        esc=${esc//\"/\\\"}
        printf '{"hookSpecificOutput":{"hookEventName":"%s","additionalContext":"%s"}}\n' \
            "$event" "$esc"
    fi
}
