#!/usr/bin/env bash
# Stop / SubagentStop hook: blocks the end of a turn while an ebuild THIS thread
# wrote still owes an `ebuild <path> manifest` run, or its package directory has
# no metadata.xml. Deterministic — no LLM call, no token cost.
#
# Cost matters here: Stop runs at the end of EVERY turn, in every project the
# plugin is enabled in. The 0.3.0 version grepped every ebuild of the overlay
# and stat-ed it (~250 ms per turn on bentoo's 583 ebuilds), and outside an
# overlay it ran `find -maxdepth 4` from the cwd (~120 ms per turn in $HOME).
# Under thin-manifests it then discarded the mtime result entirely, so a bump
# (`cp foo-1.0.ebuild foo-1.1.ebuild`, Manifest untouched) passed the gate.
#
# Candidates are now exactly the ebuilds the PostToolUse hooks saw this thread
# write (Write/Edit, cp/mv/sed/install/tee), recorded per session and per
# subagent by manifest-reminder.sh (see hook_touched_file):
#   * Stop         -> the main thread's set only. A package a subagent is still
#                     writing, or another concurrent session's untracked package,
#                     is not this thread's to finish — both used to block here.
#   * SubagentStop -> that subagent's set (any agent type; it exits at once
#                     when the subagent wrote nothing, which read-only agents
#                     never do).
# Each candidate is judged by hook_manifest_needs_regen (lib/hook-common.sh),
# which under thin-manifests asks the question that matters: does a DIST line
# carry this version's distfile?
#
# Returns:
#   exit 0                                                       -> allow stop
#   exit 0 + JSON {decision:block,reason:...} (canonical for Stop) -> block
set -euo pipefail

# shellcheck source=scripts/lib/hook-common.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/hook-common.sh"

PAYLOAD=""
[[ -t 0 ]] || PAYLOAD="$(cat)"

HAVE_JQ=0
command -v jq >/dev/null 2>&1 && HAVE_JQ=1

# Stop-hook loop guard (canonical per docs/en/hooks): exit 0 if the previous
# turn was already blocked by this hook, to avoid Claude pingponging.
if [[ -n "$PAYLOAD" && $HAVE_JQ -eq 1 ]]; then
    [[ "$(printf '%s' "$PAYLOAD" | jq -r '.stop_hook_active // false')" = "true" ]] && exit 0
fi

TOUCHED=$(hook_touched_file "$PAYLOAD")

CANDIDATES=()
if [[ -n "$TOUCHED" && -s "$TOUCHED" ]]; then
    mapfile -t CANDIDATES < "$TOUCHED"
fi

# Nothing written by this thread: the common case, and the only one outside an
# overlay. Return before touching the filesystem.
(( ${#CANDIDATES[@]} == 0 )) && exit 0

declare -A SEEN=() THIN_OF=() NOMETA=()
STALE=()
PENDING=()
for eb in "${CANDIDATES[@]}"; do
    [[ -n "$eb" && -z "${SEEN[$eb]+x}" ]] || continue
    SEEN["$eb"]=1
    [[ -f "$eb" ]] || continue
    root=$(hook_overlay_root "$eb") || continue
    if [[ -z "${THIN_OF[$root]+x}" ]]; then
        THIN_OF["$root"]=0
        hook_is_thin "$root" && THIN_OF["$root"]=1
    fi
    dir=$(dirname -- "$eb")
    pkg="$(basename -- "$(dirname -- "$dir")")/$(basename -- "$dir")"
    if hook_manifest_needs_regen "$eb" "${THIN_OF[$root]}"; then
        STALE+=("$pkg/$(basename -- "$eb"): Manifest has no DIST entry — run \`$(hook_manifest_cmd "$eb")\`")
        PENDING+=("$eb")
    fi
    # A package directory written this turn must carry metadata.xml (this used
    # to be ebuild-creator-validate.sh, a SubagentStop hook whose matcher never
    # matched; package creation now runs inline, so the check lives here).
    if [[ ! -f "$dir/metadata.xml" && -z "${NOMETA[$dir]+x}" ]]; then
        NOMETA["$dir"]=1
        STALE+=("$pkg: no metadata.xml")
        PENDING+=("$eb")
    fi
done

# Keep only what is still owed, so a fixed package stops being re-checked.
if [[ -n "$TOUCHED" ]]; then
    if (( ${#PENDING[@]} > 0 )); then
        printf '%s\n' "${PENDING[@]}" > "$TOUCHED"
    else
        rm -f -- "$TOUCHED"
    fi
fi

if (( ${#STALE[@]} > 0 )); then
    REASON="Package(s) written this turn are incomplete: $(printf '%s; ' "${STALE[@]}")"
    REASON="${REASON%; }"
    if (( HAVE_JQ )); then
        jq -Rn --arg r "$REASON" '{decision:"block", reason:$r}'
    else
        ESCAPED=${REASON//\\/\\\\}
        ESCAPED=${ESCAPED//\"/\\\"}
        printf '{"decision":"block","reason":"%s"}\n' "$ESCAPED"
    fi
fi

exit 0
