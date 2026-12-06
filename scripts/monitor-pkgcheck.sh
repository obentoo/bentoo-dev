#!/usr/bin/env bash
# Background monitor: runs `pkgcheck scan --keywords=error` against the cached
# overlay (resolved via ${CLAUDE_PLUGIN_DATA}/overlay.json) and notifies Claude
# of ERROR-level findings that are NEW since the previous scan. Each stdout
# line becomes a Claude notification, so stdout is a context budget.
#
# This is the single pkgcheck path in the plugin. A separate scheduled variant
# used to exist and ran the same scan on a cron-style interval; the docs are
# explicit that a monitor "avoids polling altogether and is often more
# token-efficient and responsive than re-running a prompt on an interval", so
# the monitor absorbed its one distinct feature -- a persistent log -- rather
# than the two coexisting and drifting apart.
#
# Why a baseline: a real overlay carries a standing set of error findings, most
# of them by design (bentoo: 619, 300 of them MasterPackageClobbered — the
# overlay overriding ::gentoo is the point of the overlay). Re-emitting the
# whole set whenever any line changed put ~1.3k lines (~115 KB) into context on
# the first scan of every session. Now:
#   * the first scan records a baseline and emits ONE summary line;
#   * later scans emit only findings absent from the previous scan, capped;
#   * a scan runs only when the tree changed (HEAD + `git status` fingerprint):
#     loading the repo costs ~8-10 s of CPU even to check a single package, so
#     the old unconditional 5-minute loop burned that on an idle session.
#
# Full results are appended to ${CLAUDE_PLUGIN_DATA}/pkgcheck.log (trimmed to
# the last 5000 lines) so a scan result outlives the session that observed it.
#
# OPT-IN (0.5.0). Off unless the `pkgcheck_watch` userConfig option is true.
# Monitor commands cannot receive ${user_config.*} safely, so the value is read
# from, in order: BENTOO_DEV_PKGCHECK_WATCH, CLAUDE_PLUGIN_OPTION_PKGCHECK_WATCH,
# then pluginConfigs["bentoo-dev@…"].options.pkgcheck_watch in the user's
# Claude Code settings.json. Disabled -> exits at once, printing nothing.
#
# Never scans a writable checkout in place: `pkgcheck scan` rewrites
# metadata/md5-cache in the tree it scans (it dirtied 40 files in a checkout
# another session was committing from). A writable overlay is mirrored
# (rsync, else cp) into ${CLAUDE_PLUGIN_DATA}/pkgcheck-mirror without .git, and
# the mirror is scanned; a read-only tree (/var/db/repos/…) is scanned as is.
#
# No-ops when pkgcheck is missing or when the overlay cache is absent.
set -euo pipefail

watch_enabled() {
    local v="${BENTOO_DEV_PKGCHECK_WATCH:-${CLAUDE_PLUGIN_OPTION_PKGCHECK_WATCH:-}}" f
    if [[ -z "$v" ]] && command -v jq >/dev/null 2>&1; then
        f="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json"
        [[ -f "$f" ]] && v=$(jq -r '[(.pluginConfigs // {}) | to_entries[]
                | select(.key | startswith("bentoo-dev@")) | .value.options.pkgcheck_watch
                | select(. != null)] | first // empty | tostring' "$f" 2>/dev/null || true)
    fi
    case "${v,,}" in true|1|yes|on) return 0 ;; esac
    return 1
}
watch_enabled || exit 0

POLL_SECS="${BENTOO_DEV_PKGCHECK_INTERVAL:-300}"
MAX_LINES="${BENTOO_DEV_PKGCHECK_MAX_LINES:-20}"

if ! command -v pkgcheck >/dev/null 2>&1; then
    echo "[bentoo-dev:monitor-pkgcheck] pkgcheck not installed; monitor idle"
    exit 0
fi

if [[ -z "${CLAUDE_PLUGIN_DATA:-}" || ! -f "${CLAUDE_PLUGIN_DATA}/overlay.json" ]]; then
    echo "[bentoo-dev:monitor-pkgcheck] overlay cache missing; monitor idle"
    exit 0
fi

OVERLAY=""
if command -v jq >/dev/null 2>&1; then
    OVERLAY=$(jq -r '.root // empty' "${CLAUDE_PLUGIN_DATA}/overlay.json")
fi

if [[ -z "$OVERLAY" || ! -d "$OVERLAY" ]]; then
    echo "[bentoo-dev:monitor-pkgcheck] no valid overlay root cached; monitor idle"
    exit 0
fi

SCAN_DIR="$OVERLAY"
MIRROR="$CLAUDE_PLUGIN_DATA/pkgcheck-mirror"
# sync_mirror: refresh the private copy that pkgcheck may write into.
sync_mirror() {
    if command -v rsync >/dev/null 2>&1; then
        mkdir -p "$MIRROR"
        rsync -a --delete --exclude=/.git "$OVERLAY/" "$MIRROR/"
    else
        rm -rf -- "$MIRROR"
        cp -a --reflink=auto -- "$OVERLAY" "$MIRROR"
        rm -rf -- "$MIRROR/.git"
    fi
}
[[ -w "$OVERLAY" ]] && SCAN_DIR="$MIRROR"

LOG="$CLAUDE_PLUGIN_DATA/pkgcheck.log"
PREV="$CLAUDE_PLUGIN_DATA/pkgcheck-baseline.txt"
CUR="$CLAUDE_PLUGIN_DATA/pkgcheck-current.txt"
# A baseline left by another overlay or session would mark every finding new.
rm -f -- "$PREV"

# Lowest CPU and I/O priority: this competes with the user's emerge, not with Claude.
LOW=()
command -v nice >/dev/null 2>&1 && LOW+=(nice -n 19)
command -v ionice >/dev/null 2>&1 && LOW+=(ionice -c 3)

fingerprint() {
    if [[ -d "$OVERLAY/.git" ]]; then
        { git -C "$OVERLAY" rev-parse HEAD; git -C "$OVERLAY" status --porcelain; } 2>/dev/null \
            | sha256sum | cut -d' ' -f1
    else
        # Not a git checkout: there is no cheap change signal, scan every poll.
        date +%s
    fi
}

LAST_FP=""
while :; do
    FP=$(fingerprint)
    if [[ "$FP" != "$LAST_FP" ]]; then
        LAST_FP="$FP"
        # One stable line per finding so scans can be diffed. pkgcheck exits
        # non-zero when it finds issues, which is not a monitor failure.
        [[ "$SCAN_DIR" == "$MIRROR" ]] && { sync_mirror || true; }
        (cd "$SCAN_DIR" && "${LOW[@]}" pkgcheck scan --keywords=error -R FormatReporter \
            --format '{category}/{package}:{version} {name}: {desc}' 2>/dev/null) \
            | sort -u > "$CUR" || true

        {
            printf '=== %s — pkgcheck scan (%s): %s finding(s) ===\n' \
                "$(date -Iseconds)" "$OVERLAY" "$(wc -l < "$CUR")"
            cat "$CUR"
            echo
        } >> "$LOG" 2>/dev/null || true
        if [[ -f "$LOG" ]] && (( $(wc -l < "$LOG") > 5000 )); then
            tail -n 5000 "$LOG" > "$LOG.tmp" && mv "$LOG.tmp" "$LOG"
        fi

        if [[ ! -f "$PREV" ]]; then
            if [[ -s "$CUR" ]]; then
                top=$(awk '{sub(/:$/, "", $2); print $2}' "$CUR" | sort | uniq -c | sort -rn | head -3 \
                    | awk '{printf "%s%s %s", sep, $1, $2; sep=", "}')
                echo "[bentoo-dev:pkgcheck] baseline: $(wc -l < "$CUR") pre-existing error finding(s) (${top}); only new ones will be reported. Full list: $LOG"
            fi
        else
            mapfile -t NEW < <(comm -13 "$PREV" "$CUR")
            FIXED=$(comm -23 "$PREV" "$CUR" | wc -l)
            for line in "${NEW[@]:0:MAX_LINES}"; do
                echo "[bentoo-dev:pkgcheck] NEW $line"
            done
            if (( ${#NEW[@]} > MAX_LINES )); then
                echo "[bentoo-dev:pkgcheck] … and $(( ${#NEW[@]} - MAX_LINES )) more new finding(s); see $LOG"
            fi
            (( FIXED > 0 )) && echo "[bentoo-dev:pkgcheck] $FIXED finding(s) resolved since the previous scan"
        fi
        mv -f -- "$CUR" "$PREV"
    fi
    sleep "$POLL_SECS"
done
