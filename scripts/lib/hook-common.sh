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

# hook_split_commands <command>
# Prints one simple command per line: splits on newlines, `;`, `&&`, `||`, `|`.
# A tokenizer, not a parser — quoting, `$()` and heredoc bodies are not
# understood (a heredoc body just becomes lines that match no known command).
hook_split_commands() {
    sed -E 's/(\&\&|\|\||;|\|)/\n/g' <<<"$1"
}

# hook_resolve <dir> <path> -> absolute path, lexically (it may not exist yet).
hook_resolve() {
    local dir="$1" p="$2"
    p="${p%\"}"; p="${p#\"}"; p="${p%\'}"; p="${p#\'}"
    [[ "$p" == "~"* ]] && p="${HOME}${p#\~}"
    [[ "$p" == /* ]] || p="$dir/$p"
    realpath -m -- "$p"
}

# hook_cmd_write_targets <command> <cwd>
# Prints the absolute path of every *.ebuild the command WRITES, judged from
# the syntax alone:
#   sed/perl with -i (in place) -> its .ebuild operands
#   cp/mv/install/ln, git mv     -> the destination (or dir/<basename> of each
#                                   .ebuild source when the destination is a dir)
#   tee                          -> its .ebuild operands
#   pycargoebuild -i X / -o Y    -> X / Y
#   `> x.ebuild`, `>> x.ebuild`  -> x.ebuild
# Why syntax and not "any .ebuild token in a cp|mv|sed command": over 234 real
# sessions the Manifest reminder fired 1,030 times, ~13 of them justified — 386
# on read-only `sed -n`, 337 on compound commands that merely contained
# sed/cp/mv next to an ebuild path the command only read.
# `cd DIR` segments are followed; `NAME=value` segments and $PWD / $HOME are
# expanded in operands; any other `$` operand cannot be evaluated and is skipped.
hook_cmd_write_targets() {
    local cmd="$1" base="$2" seg word a dest i j n src opt
    local -a t ops
    local -A vars=([PWD]="$base" [HOME]="$HOME")
    while IFS= read -r seg; do
        read -ra t <<<"$seg" || true
        n=${#t[@]}
        (( n == 0 )) && continue
        # Expand tracked variables in every token.
        for (( j = 0; j < n; j++ )); do
            a="${t[j]}"
            [[ "$a" == *'$'* ]] || continue
            local k
            for k in "${!vars[@]}"; do
                a="${a//\$\{$k\}/${vars[$k]}}"
                a="${a//\$$k\//${vars[$k]}/}"
                [[ "$a" == "\$$k" ]] && a="${vars[$k]}"
            done
            t[j]="$a"
        done
        # Output redirections, anywhere in the segment.
        for (( j = 0; j < n; j++ )); do
            a="${t[j]}"
            case "$a" in
                '>'|'>>'|'1>'|'1>>'|'>|')
                    [[ "${t[j+1]:-}" == *.ebuild && "${t[j+1]:-}" != *'$'* ]] \
                        && hook_resolve "$base" "${t[j+1]}" ;;
                '>'*.ebuild|'1>'*.ebuild)
                    a="${a#1}"; a="${a#>}"; a="${a#>}"; a="${a#|}"
                    [[ "$a" != *'$'* ]] && hook_resolve "$base" "$a" ;;
            esac
        done
        i=0
        # A segment of bare assignments defines variables for later segments.
        while (( i < n )) && [[ "${t[i]}" =~ ^([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]]; do
            a="${BASH_REMATCH[2]}"; a="${a%\"}"; a="${a#\"}"
            [[ "$a" == *'$'* ]] || vars["${BASH_REMATCH[1]}"]="$a"
            i=$(( i + 1 ))
        done
        while (( i < n )) && [[ "${t[i]}" =~ ^(sudo|command|env|exec|nice|ionice|timeout)$ ]]; do
            i=$(( i + 1 ))
        done
        (( i < n )) || continue
        word="${t[i]##*/}"
        i=$(( i + 1 ))
        if [[ "$word" == git ]]; then
            while (( i < n )) && [[ "${t[i]}" == -* ]]; do
                if [[ "${t[i]}" == -C ]]; then
                    base=$(hook_resolve "$base" "${t[i+1]:-.}"); i=$(( i + 1 ))
                fi
                i=$(( i + 1 ))
            done
            [[ "${t[i]:-}" == mv ]] || continue
            word="mv"; i=$(( i + 1 ))
        fi
        ops=(); opt=""
        local inplace=0 tdir=""
        for (( ; i < n; i++ )); do
            a="${t[i]}"
            if [[ -n "$opt" ]]; then
                case "$opt" in
                    t) tdir="$a" ;;
                    pi) ops+=("in:$a") ;;
                    po) ops+=("out:$a") ;;
                esac
                opt=""; continue
            fi
            case "$word:$a" in
                sed:--in-place*|perl:-*i*) inplace=1; continue ;;
                sed:-i*|sed:-[a-zA-Z]*i*) inplace=1; continue ;;
                sed:-e|sed:-f|sed:--expression|sed:--file) i=$(( i + 1 )); continue ;;
                cp:-t|mv:-t|install:-t|ln:-t) opt=t; continue ;;
                cp:--target-directory=*|mv:--target-directory=*|install:--target-directory=*)
                    tdir="${a#*=}"; continue ;;
                pycargoebuild:-i|pycargoebuild:--input) opt=pi; continue ;;
                pycargoebuild:-o|pycargoebuild:--output) opt=po; continue ;;
            esac
            [[ "$a" == -* || "$a" == '>'* || "$a" == '<'* || "$a" == [0-9]'>'* ]] && continue
            [[ "$a" == *'$'* ]] && continue
            ops+=("$a")
        done
        case "$word" in
            sed|perl)
                (( inplace )) || continue
                for a in ${ops[@]+"${ops[@]}"}; do
                    [[ "$a" == *.ebuild ]] && hook_resolve "$base" "$a"
                done ;;
            tee)
                for a in ${ops[@]+"${ops[@]}"}; do
                    [[ "$a" == *.ebuild ]] && hook_resolve "$base" "$a"
                done ;;
            pycargoebuild)
                for a in ${ops[@]+"${ops[@]}"}; do
                    [[ "$a" == in:*.ebuild || "$a" == out:*.ebuild ]] && hook_resolve "$base" "${a#*:}"
                done ;;
            cp|mv|install|ln)
                if [[ -n "$tdir" ]]; then
                    dest=$(hook_resolve "$base" "$tdir")
                    for src in ${ops[@]+"${ops[@]}"}; do
                        [[ "$src" == *.ebuild ]] && printf '%s/%s\n' "$dest" "${src##*/}"
                    done
                    continue
                fi
                (( ${#ops[@]} >= 2 )) || continue
                dest="${ops[${#ops[@]}-1]}"
                if [[ "$dest" == *.ebuild ]]; then
                    hook_resolve "$base" "$dest"
                else
                    dest=$(hook_resolve "$base" "$dest")
                    [[ -d "$dest" ]] || continue
                    for src in "${ops[@]:0:${#ops[@]}-1}"; do
                        [[ "$src" == *.ebuild ]] && printf '%s/%s\n' "$dest" "${src##*/}"
                    done
                fi ;;
            cd)
                [[ -n "${ops[0]:-}" ]] && base=$(hook_resolve "$base" "${ops[0]}")
                vars[PWD]="$base" ;;
        esac
    done < <(hook_split_commands "${cmd}")
}

# hook_ebuild_targets <payload>
# Prints one existing *.ebuild path per line, absolute, deduplicated: the
# Write/Edit file_path, or what a Bash command wrote (hook_cmd_write_targets).
# A Bash target must also have changed in the last BENTOO_DEV_FRESH_SECS (15 s)
# — ctime, not mtime: `mv` keeps the mtime but a rename still bumps the ctime.
hook_ebuild_targets() {
    local payload="$1" fp cmd cwd tok now
    fp=$(hook_json_field "$payload" \
        '.tool_input.file_path // .tool_input.path // .file_path // .path // empty' \
        'file_path')
    if [[ -n "$fp" ]]; then
        [[ "$fp" == *.ebuild && -f "$fp" ]] && readlink -f -- "$fp"
        return 0
    fi

    cmd=$(hook_json_field "$payload" '.tool_input.command // empty' 'command')
    [[ -z "$cmd" ]] && return 0
    # Cheap exit: nothing that can write an ebuild.
    grep -qE '(^|[[:space:];&|(])(cp|mv|sed|perl|install|ln|tee|pycargoebuild)([[:space:]]|$)|>[[:space:]]*[^[:space:]]*\.ebuild' <<<"$cmd" \
        || return 0
    cwd=$(hook_json_field "$payload" '.cwd // empty' 'cwd')
    [[ -n "$cwd" && -d "$cwd" ]] || cwd="$(pwd)"

    now=$(date +%s)
    while IFS= read -r tok; do
        [[ -f "$tok" ]] || continue
        (( now - $(stat -c %Z -- "$tok" 2>/dev/null || echo 0) <= ${BENTOO_DEV_FRESH_SECS:-15} )) || continue
        readlink -f -- "$tok"
    done < <(hook_cmd_write_targets "$cmd" "$cwd") | awk '!seen[$0]++'
}

# hook_edit_touches_sources <payload> <ebuild>
# Returns 0 when an Edit payload changed something that decides the distfiles:
# SRC_URI itself, CRATES / GIT_CRATES / EGO_SUM, a URL or a `name@version`
# crate line, or any variable SRC_URI expands (followed one level: MY_P ->
# MY_PV). 44 reminders in the mined sessions came from Edits that changed only
# dependencies or phases. Non-Edit payloads, and payloads that cannot be read
# without jq, return 0 (unknown means check).
hook_edit_touches_sources() {
    local payload="$1" eb="$2" old new diff srcblock v
    local -a names=(SRC_URI CRATES GIT_CRATES EGO_SUM EGO_VENDOR)
    command -v jq >/dev/null 2>&1 || return 0
    old=$(jq -r '.tool_input.old_string // empty' <<<"$payload" 2>/dev/null)
    new=$(jq -r '.tool_input.new_string // empty' <<<"$payload" 2>/dev/null)
    [[ -z "$old" && -z "$new" ]] && return 0
    diff="${old}"$'\n'"${new}"
    grep -qE 'https?://|^[[:space:]]*[A-Za-z0-9_.-]+@[0-9]' <<<"$diff" && return 0
    srcblock=$(awk '
        f { print; if (index($0, "\"")) f = 0; next }
        /^[[:space:]]*SRC_URI\+?=/ { print; if (gsub(/"/, "\"") < 2) f = 1 }' "$eb" 2>/dev/null)
    mapfile -t -O "${#names[@]}" names < <(grep -oE '\$\{?[A-Z_][A-Z0-9_]*' <<<"$srcblock" \
        | tr -d '{$' | grep -vxE 'P|PN|PV|PR|PF|PVR|WORKDIR|S|T|D|ED|FILESDIR' | sort -u)
    for v in "${names[@]:5}"; do
        mapfile -t -O "${#names[@]}" names < <(grep -E "^[[:space:]]*${v}=" "$eb" 2>/dev/null \
            | grep -oE '\$\{?[A-Z_][A-Z0-9_]*' | tr -d '{$' \
            | grep -vxE 'P|PN|PV|PR|PF|PVR' | sort -u)
    done
    for v in "${names[@]}"; do
        grep -qE "(^|[^A-Za-z0-9_])${v}\+?=" <<<"$diff" && return 0
    done
    return 1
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
# neither is not flagged. One that spells the version its own way
# (imagemagick-7.1.2.39 -> ImageMagick-7.1.2-39.tar.xz) used to be flagged on
# every turn, whatever the Manifest held, so a miss is settled by the names
# SRC_URI really gives (hook_manifest_is_complete) before it is reported.
hook_manifest_needs_regen() {
    hook_manifest_looks_stale "$1" "$2" || return 1
    (( $2 )) || return 0
    ! hook_manifest_is_complete "$1"
}

# hook_manifest_is_complete <ebuild>
# Returns 0 when Portage, asked for the distfiles of <ebuild>'s SRC_URI, names
# only files the Manifest has a DIST line for. Anything else returns 1: a
# missing name, no Portage here, an ebuild it cannot source, 8 s gone by. Costs
# 1-3 s, which is why only a suspected ebuild pays for it.
hook_manifest_is_complete() {
    local eb="$1" lib root mf names
    lib="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    mf="$(dirname -- "$eb")/Manifest"
    [[ -f "$mf" ]] || return 1
    command -v portageq >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1 || return 1
    root=$(hook_overlay_root "$eb") || return 1
    # shellcheck disable=SC2016  # expanded by the inner shell
    names=$(timeout 8 bash -c '
        set -euo pipefail
        . "$1/portage-root.sh"
        work=$(mktemp -d)
        trap '\''rm -rf -- "$work"'\'' EXIT
        trap "exit 1" TERM
        cr=$(PR_DISTDIR="$work/distfiles" pr_make_root "$work" "$2")
        PORTAGE_CONFIGROOT="$cr" python3 -I "$1/fetchmap.py" --names "$3"
    ' _ "$lib" "$root" "$eb" 2>/dev/null | sort -u) || return 1
    [[ -n "$names" ]] || return 1
    [[ -z "$(comm -23 <(printf '%s\n' "$names") \
        <(awk '$1 == "DIST" { print $2 }' "$mf" | sort -u))" ]]
}

# hook_manifest_looks_stale <ebuild> <thin:0|1>
# The cheap half of hook_manifest_needs_regen: reads the two files, runs nothing.
hook_manifest_looks_stale() {
    local eb="$1" thin="$2" dir mf pv base dist h
    local -a hashes=()
    local assigns
    # Only a non-empty SRC_URI owes a distfile: `SRC_URI=""` (or none) does not.
    assigns=$(grep -E '^[[:space:]]*SRC_URI\+?=' "$eb" 2>/dev/null) || return 1
    grep -qvE "^[[:space:]]*SRC_URI\+?=(\"\"|''|)[[:space:]]*$" <<<"$assigns" || return 1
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

# hook_manifest_cmd <ebuild>
# The command that refreshes <ebuild>'s Manifest, always with an explicit
# target: `pkgdev manifest` with no target rewrites every Manifest under the
# cwd, which at the overlay root is the whole tree. pkgdev is preferred (the
# mined sessions used it 211 times vs 21 for `ebuild … manifest`); it must run
# inside the repository, hence the `cd`.
hook_manifest_cmd() {
    local eb="$1" root dir
    dir=$(dirname -- "$eb")
    if command -v pkgdev >/dev/null 2>&1 && root=$(hook_overlay_root "$eb"); then
        printf 'cd %s && pkgdev manifest %s/%s' "$root" \
            "$(basename -- "$(dirname -- "$dir")")" "$(basename -- "$dir")"
    else
        printf 'ebuild %s manifest' "$eb"
    fi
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
