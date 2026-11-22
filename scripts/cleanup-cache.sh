#!/usr/bin/env bash
# SessionEnd hook: removes stale ${CLAUDE_PLUGIN_DATA}/overlay.json when the
# session ends, so a future session starts with a clean detection cycle.
# Long-lived caches that should survive sessions (pkgcheck snapshots, distfile
# metadata) are left untouched.
#
# SessionEnd has no decision control (observability only) — exit 0 always.
set -euo pipefail

[[ -z "${CLAUDE_PLUGIN_DATA:-}" ]] && exit 0
[[ -d "$CLAUDE_PLUGIN_DATA" ]] || exit 0

CACHE="$CLAUDE_PLUGIN_DATA/overlay.json"
[[ -f "$CACHE" ]] && rm -f -- "$CACHE"

# Touched-ebuild sets (hook_touched_file): drop this session's, and any left
# behind by a session that crashed instead of ending, so the directory does
# not grow without bound.
PAYLOAD=""
[[ -t 0 ]] || PAYLOAD="$(cat)"
if [[ -n "$PAYLOAD" ]] && command -v jq >/dev/null 2>&1; then
    SID=$(printf '%s' "$PAYLOAD" | jq -r '.session_id // empty')
    SID="${SID//[^A-Za-z0-9_-]/}"
    [[ -n "$SID" ]] && rm -f -- "$CLAUDE_PLUGIN_DATA/touched-ebuilds.$SID" \
        "$CLAUDE_PLUGIN_DATA/touched-ebuilds.$SID".*
fi
find "$CLAUDE_PLUGIN_DATA" -maxdepth 1 -name 'touched-ebuilds*' -mtime +7 -delete 2>/dev/null || true

exit 0
