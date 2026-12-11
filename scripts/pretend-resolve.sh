#!/usr/bin/env bash
# pretend-resolve.sh — `emerge -pv` against a private config root in which the
# overlay is the CHECKOUT you are editing (not the synced copy), without root.
#
# Usage:
#   pretend-resolve.sh [--overlay PATH] [--use "ATOM FLAGS"]... [--target IMPL]
#                      <atom>... [-- <extra emerge args>]
#
#   --overlay  overlay checkout (default: the overlay containing the cwd; with
#              none, the system repos are used unchanged)
#   --use      a package.use line for this run only (repeatable)
#   --target   a Python implementation, e.g. python3_15: for every atom
#              given, enables `python_targets_<impl>` (python-r1),
#              `PYTHON_SINGLE_TARGET: -* <impl>` (python-single-r1) and USE
#              `python` (Python support behind a flag); flags an ebuild lacks
#              are ignored. The resolver then asks for the same target on each
#              Python dependency, and fails when one does not support it. An
#              atom whose PYTHON_TARGETS / PYTHON_SINGLE_TARGET lacks the target
#              and whose PYTHON_COMPAT lacks it too is reported as UNSUPPORTED;
#              one whose profile masks the target as MASKED. Both make the
#              verdict UNSATISFIABLE.
#
# Verdict (last line), exit status:
#   VERDICT: RESOLVES                      0
#   VERDICT: NEEDS CHANGES (USE/keywords)  2  — the lines emerge proposed follow
#   VERDICT: UNSATISFIABLE                 1  — emerge's reason follows
#
# Nothing is fetched, built or merged: emerge runs with --pretend.
set -euo pipefail
PR_PROG=pretend-resolve
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/portage-root.sh
. "$SELF_DIR/lib/portage-root.sh"

usage() { sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

OVERLAY="" TARGET=""
USES=() ATOMS=() EXTRA=()
while (( $# )); do
    case "$1" in
        -h|--help) usage 0 ;;
        --overlay=*) OVERLAY="${1#*=}" ;;
        --overlay) OVERLAY="${2:?}"; shift ;;
        --use=*) USES+=("${1#*=}") ;;
        --use) USES+=("${2:?}"); shift ;;
        --target=*) TARGET="${1#*=}" ;;
        --target) TARGET="${2:?}"; shift ;;
        --) shift; EXTRA=("$@"); break ;;
        -*) pr_die "unknown option: $1 (emerge options go after --)" ;;
        *) ATOMS+=("$1") ;;
    esac
    shift
done
(( ${#ATOMS[@]} > 0 )) || usage 1
if [[ -n "$TARGET" ]]; then
    [[ "$TARGET" =~ ^(python3_[0-9]+t?|pypy3(_[0-9]+)?)$ ]] || pr_die "--target looks wrong: $TARGET (e.g. python3_15)"
    for a in "${ATOMS[@]}"; do
        USES+=("$a python python_targets_$TARGET" "$a PYTHON_SINGLE_TARGET: -* $TARGET")
    done
fi

if [[ -n "$OVERLAY" ]]; then
    ROOT=$(pr_overlay_root "$OVERLAY") || pr_die "not an overlay: $OVERLAY"
else
    ROOT=$(pr_overlay_root "$PWD" 2>/dev/null || true)
fi

WORK=$(mktemp -d "${TMPDIR:-/tmp}/bentoo-dev-resolve.XXXXXX")
trap 'rm -rf -- "$WORK"' EXIT
if [[ -n "$ROOT" ]]; then
    CR=$(pr_make_root "$WORK" "$ROOT")
    echo "pretend-resolve: overlay $(pr_repo_name "$ROOT") -> $ROOT"
else
    # No overlay to redirect: a private root over the system repos.
    tmpov="$WORK/none"
    mkdir -p "$tmpov/profiles" "$tmpov/metadata"
    echo bentoo-dev-none > "$tmpov/profiles/repo_name"
    echo 'masters = gentoo' > "$tmpov/metadata/layout.conf"
    CR=$(pr_make_root "$WORK" "$tmpov")
    echo "pretend-resolve: no overlay checkout; using the system repositories"
fi

if (( ${#USES[@]} > 0 )); then
    pu="$CR/etc/portage/package.use"
    if [[ -L "$pu" ]]; then
        target=$(readlink -f -- "$pu"); rm -f -- "$pu"; mkdir -p "$pu"
        if [[ -d "$target" ]]; then
            for f in "$target"/*; do [[ -e "$f" ]] && ln -s -- "$f" "$pu/"; done
        elif [[ -f "$target" ]]; then
            ln -s -- "$target" "$pu/00-system"
        fi
    fi
    mkdir -p "$pu"
    printf '%s\n' "${USES[@]}" > "$pu/zz-bentoo-dev"
fi

command -v emerge >/dev/null 2>&1 || pr_die "emerge not found (sys-apps/portage)"
LOG="$WORK/emerge.log"
set +e
PORTAGE_CONFIGROOT="$CR" emerge --pretend --verbose --oneshot --color=n \
    ${EXTRA[@]+"${EXTRA[@]}"} "${ATOMS[@]}" > "$LOG" 2>&1
rc=$?
set -e
cat "$LOG"
echo
# target_state <emerge line> -> on | off | masked | absent: how the line's
# PYTHON_TARGETS / PYTHON_SINGLE_TARGET groups show $TARGET. Tokens look like
# `python3_15`, `-python3_15`, `python3_15*`, `-python3_15%*`, `(-python3_15)`
# (parentheses = forced or masked by the profile).
target_state() {
    local groups tok state=absent
    groups=$(grep -oE '(PYTHON_TARGETS|PYTHON_SINGLE_TARGET)="[^"]*"' <<<"$1" | sed -E 's/^[A-Z_]+="//; s/"$//' || true)
    for tok in $groups; do
        case "${tok//[*%]/}" in
            "$TARGET") echo on; return ;;
            "-$TARGET") state=off ;;
            "(-$TARGET)") [[ "$state" == off ]] || state=masked ;;
            "($TARGET)") echo on; return ;;
        esac
    done
    echo "$state"
}
# repo_location <repo name> -> its location in the private repos.conf
repo_location() {
    awk -v r="[$1]" '
        /^\[/ { s = ($0 == r) }
        s && /^location[[:space:]]*=/ { sub(/^location[[:space:]]*=[[:space:]]*/, ""); print; exit }' \
        "$CR/etc/portage/repos.conf"
}
# compat_has_target <emerge line> -> 0 when the resolved ebuild's
# PYTHON_COMPAT (brace ranges expanded, never executed) lists $TARGET.
compat_has_target() {
    local cpv repo loc cat pf eb
    cpv=$(grep -oE '(^- |\] )[^ ]+::[^ ]+' <<<"$1" | head -1 | sed -E 's/^(- |\] )//') || return 1
    repo=${cpv##*::}; cpv=${cpv%%::*}; cpv=${cpv%%:*}
    cat=${cpv%%/*}; pf=${cpv#*/}
    loc=$(repo_location "$repo")
    [[ -n "$loc" ]] || return 1
    # The package dir is the PF minus its version; a glob avoids parsing it.
    eb=$(find "$loc/$cat" -mindepth 2 -maxdepth 2 -name "${pf}.ebuild" -print -quit 2>/dev/null)
    [[ -n "$eb" ]] || return 1
    local impls
    impls=$("$SELF_DIR/python-compat.sh" "$eb") || return 1
    [[ " ${impls#* } " == *" $TARGET "* ]]
}
# check_targets -> prints MASKED / UNSUPPORTED lines; returns 1 when any.
# Reads both the merge list (`[ebuild ...] cpv::repo`) and emerge's "unmet
# requirements" block (`- cpv::repo USE=...`): a python-single-r1 ebuild
# whose PYTHON_COMPAT lacks the target fails REQUIRED_USE there instead.
check_targets() {
    local a cp line unsup=() masked=()
    for a in "${ATOMS[@]}"; do
        cp=$(sed -E 's/^[<>=~!]+//; s/:.*$//; s/\[.*$//; s/-[0-9][^/]*$//' <<<"$a")
        line=$(grep -E "^(\[(ebuild|binary)[^]]*\]|-) ${cp//+/\\+}-[0-9][^ ]*::" "$LOG" | head -1 || true)
        [[ -n "$line" ]] || continue
        case "$(target_state "$line")" in
            on) ;;
            off) echo "pretend-resolve: note: $a lists ${TARGET} but emerge left it disabled" ;;
            masked) masked+=("$a") ;;
            absent)
                # emerge printed no group naming the target. PYTHON_COMPAT of
                # the resolved ebuild is the fallback source of truth.
                if compat_has_target "$line"; then
                    echo "pretend-resolve: note: emerge printed no Python target group with ${TARGET} for $a; its PYTHON_COMPAT lists it"
                else
                    unsup+=("$a")
                fi ;;
        esac
    done
    (( ${#masked[@]} == 0 )) || echo "pretend-resolve: MASKED — ${TARGET} is in the PYTHON_COMPAT of ${masked[*]} but the profile masks it (use.mask / package.use.mask)"
    (( ${#unsup[@]} == 0 )) || echo "pretend-resolve: UNSUPPORTED — ${TARGET} is not in the PYTHON_COMPAT of: ${unsup[*]}"
    (( ${#masked[@]} + ${#unsup[@]} == 0 ))
}
if (( rc != 0 )); then
    echo "pretend-resolve: emerge exited $rc. Reason:"
    grep -E '^(emerge: there are no|!!! |\(dependency required by|.*masked by:)' "$LOG" | head -15 | sed 's/^/  /' || true
    [[ -z "$TARGET" ]] || check_targets || true
    echo "VERDICT: UNSATISFIABLE"
    exit 1
fi
if [[ -n "$TARGET" ]] && ! check_targets; then
    echo "VERDICT: UNSATISFIABLE"
    exit 1
fi
if grep -qE 'The following (USE|keyword|license|mask) changes are necessary' "$LOG"; then
    echo "pretend-resolve: emerge proposes:"
    sed -n '/The following .* changes are necessary/,/^$/p' "$LOG" | grep -E '^[>=<~]?[A-Za-z0-9]' | head -30 | sed 's/^/  /' || true
    echo "VERDICT: NEEDS CHANGES (USE/keywords)"
    exit 2
fi
echo "VERDICT: RESOLVES"
