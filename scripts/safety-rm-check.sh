#!/usr/bin/env bash
# PreToolUse Bash hook for Gentoo overlays: asks before a command removes the
# last ebuild(s) of a package directory.
#
#   "ask"  — `rm` / `git rm` would leave an overlay package directory with no
#            ebuild, or a recursive / globbed rm reaches into an overlay
#            package. A deliberate package drop is legitimate, so this asks
#            rather than denies: the old hard deny forced the user to run the
#            `git rm` by hand.
#   allow  — every other case (exit 0, no output).
#
# How targets are found, and why: the previous version collected every token
# ending in `.ebuild` anywhere in a command that contained `rm`, and resolved it
# against the hook's own cwd. Across a month of bentoo sessions that denied
# `rm -rf $PORTAGE_TMPDIR; ebuild foo.ebuild clean install`,
# `diff /var/db/pkg/…/x.ebuild …`, `ls *.ebuild`, throwaway `/tmp/x.ebuild`,
# and `cp a.ebuild b.ebuild && git rm a.ebuild` (b did not exist yet when the
# hook looked). Now:
#   * the command is split into simple commands on `;`, `&&`, `||`, `|`;
#   * only the operands of `rm` / `git [-C dir] rm` are targets;
#   * relative operands resolve against the payload cwd, following `cd DIR`
#     segments and `git -C DIR`;
#   * files outside an overlay (no <root>/metadata/layout.conf) are ignored;
#   * an ebuild created earlier in the same command by `cp` / `mv` counts as
#     remaining.
#
# LIMITATION: still a tokenizer, not a shell parser — quoting, `$()`,
# variables and heredocs are not evaluated. It is a guard rail, not a security
# boundary; pair it with a `permissions.deny` rule for a hard block (README
# "Hardening rm").
#
# Language: `ask` reasons are rendered in the user's permission prompt, so they
# come from the scripts/lib/i18n.sh catalogs. Nothing here denies; if a `deny`
# is ever added, its reason must stay English, because Claude reads it.
set -euo pipefail

# shellcheck source=scripts/lib/i18n.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/i18n.sh"

[[ -t 0 ]] && exit 0

# shellcheck source=scripts/lib/hook-common.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/hook-common.sh"

PAYLOAD="$(cat)"
CMD=$(hook_json_field "$PAYLOAD" '.tool_input.command // empty' 'command')
[[ -z "$CMD" ]] && exit 0

# Cheap exit for the overwhelmingly common case.
grep -qE '(^|[[:space:];&|(])rm([[:space:]]|$)' <<<"$CMD" || exit 0

BASE=$(hook_json_field "$PAYLOAD" '.cwd // empty' 'cwd')
[[ -n "$BASE" && -d "$BASE" ]] || BASE="$(pwd)"

# resolve <dir> <path> -> absolute, lexically (the target may not exist yet).
resolve() {
    local dir="$1" p="$2"
    p="${p%\"}"; p="${p#\"}"; p="${p%\'}"; p="${p#\'}"
    [[ "$p" == "~"* ]] && p="${HOME}${p#\~}"
    [[ "$p" == /* ]] || p="$dir/$p"
    realpath -m -- "$p"
}

declare -A REMOVED=() CREATED=()
ASK=()

SEGMENTS=$(sed -E 's/(\&\&|\|\||;|\|)/\n/g' <<<"${CMD//$'\n'/;}")
while IFS= read -r seg; do
    read -ra t <<<"$seg"
    (( ${#t[@]} == 0 )) && continue
    i=0
    # Skip leading VAR=value assignments, `sudo`, `command`, `env`.
    while (( i < ${#t[@]} )) && [[ "${t[i]}" == *=* || "${t[i]}" =~ ^(sudo|command|env|exec)$ ]]; do
        i=$(( i + 1 ))
    done
    (( i < ${#t[@]} )) || continue
    word="${t[i]}"
    dir="$BASE"

    case "$word" in
        cd)
            [[ -n "${t[i+1]:-}" ]] && BASE=$(resolve "$BASE" "${t[i+1]}")
            continue ;;
        cp|mv|install)
            last="${t[${#t[@]}-1]}"
            [[ "$last" == *.ebuild ]] && CREATED["$(resolve "$BASE" "$last")"]=1
            continue ;;
        rm) i=$(( i + 1 )) ;;
        git)
            i=$(( i + 1 ))
            while (( i < ${#t[@]} )) && [[ "${t[i]}" == -* ]]; do
                if [[ "${t[i]}" == "-C" ]]; then
                    dir=$(resolve "$BASE" "${t[i+1]:-.}")
                    i=$(( i + 1 ))
                fi
                i=$(( i + 1 ))
            done
            [[ "${t[i]:-}" == rm ]] || continue
            i=$(( i + 1 )) ;;
        *) continue ;;
    esac

    recursive=0
    for (( ; i < ${#t[@]}; i++ )); do
        a="${t[i]}"
        if [[ "$a" == -* ]]; then
            [[ "$a" =~ ^-[a-zA-Z]*[rR] || "$a" == --recursive ]] && recursive=1
            continue
        fi
        p=$(resolve "$dir" "$a")
        if [[ "$a" == *[*?[]* && "$a" == *.ebuild* ]]; then
            # Expand the glob the way the shell will, then judge each match
            # like an explicit operand: `rm foo-0.*.ebuild` beside a foo-1.0
            # removes old versions only and needs no prompt. A glob that
            # cannot be expanded here (variables, quoting) still asks.
            mapfile -t matches < <(compgen -G "$p" || true)
            if (( ${#matches[@]} == 0 )); then
                hook_overlay_root "$(dirname -- "$p")/x.ebuild" >/dev/null 2>&1 \
                    && ASK+=("$(i18n_msg rm.ask.glob dir="$(dirname -- "$p")")")
            fi
            for m in ${matches[@]+"${matches[@]}"}; do
                [[ -f "$m" ]] && hook_overlay_root "$m" >/dev/null && REMOVED["$(realpath -m -- "$m")"]=1
            done
            continue
        fi
        if [[ "$p" == *.ebuild ]]; then
            [[ -f "$p" ]] && hook_overlay_root "$p" >/dev/null && REMOVED["$p"]=1
        elif (( recursive )) && [[ -d "$p" ]]; then
            # A whole overlay checkout whose work is all in git (a finished
            # worktree, a scratch clone) loses nothing git does not keep.
            if [[ -f "$p/metadata/layout.conf" ]] \
               && [[ "$(git -C "$p" rev-parse --show-toplevel 2>/dev/null)" == "$p" ]] \
               && [[ -z "$(git -C "$p" status --porcelain 2>/dev/null)" ]]; then
                continue
            fi
            # A recursive rm that reaches ebuilds of an overlay package. Temp
            # and build dirs ($PORTAGE_TMPDIR, /tmp/...) hold no overlay
            # layout, so they pass.
            eb=$(find "$p" -maxdepth 3 -name '*.ebuild' -type f -print -quit 2>/dev/null || true)
            [[ -n "$eb" ]] && hook_overlay_root "$eb" >/dev/null \
                && ASK+=("$(i18n_msg rm.ask.recursive path="$p")")
        fi
    done
done <<<"$SEGMENTS"

# Package directories the explicit removals would leave without any ebuild.
declare -A DIRS=()
for p in "${!REMOVED[@]}"; do DIRS["$(dirname -- "$p")"]=1; done
for d in "${!DIRS[@]}"; do
    left=0
    for eb in "$d"/*.ebuild; do
        [[ -f "$eb" && -z "${REMOVED[$eb]+x}" ]] && left=$(( left + 1 ))
    done
    for c in "${!CREATED[@]}"; do
        [[ "$(dirname -- "$c")" == "$d" && -z "${REMOVED[$c]+x}" ]] && left=$(( left + 1 ))
    done
    (( left == 0 )) && ASK+=("$(i18n_msg rm.ask.last_ebuild pkg="$(basename -- "$(dirname -- "$d")")/$(basename -- "$d")")")
done

(( ${#ASK[@]} == 0 )) && exit 0

REASON=$(printf '%s; ' "${ASK[@]}")
REASON="${REASON%; }"
if command -v jq >/dev/null 2>&1; then
    jq -n --arg r "$REASON" '{
        hookSpecificOutput: {
            hookEventName: "PreToolUse",
            permissionDecision: "ask",
            permissionDecisionReason: $r
        }
    }'
else
    esc=${REASON//\\/\\\\}
    esc=${esc//\"/\\\"}
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"ask","permissionDecisionReason":"%s"}}\n' "$esc"
fi
exit 0
