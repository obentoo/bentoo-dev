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
#   --target   a Python implementation, e.g. python3_15: adds
#              `<atom> python_targets_<impl>` for every atom given. The
#              resolver then asks for the same target on each Python
#              dependency, and fails when one does not support it. An atom
#              whose own PYTHON_TARGETS lacks the target (not in its
#              PYTHON_COMPAT: emerge silently ignores the flag) is reported
#              as UNSUPPORTED and makes the verdict UNSATISFIABLE.
#
# Verdict (last line), exit status:
#   VERDICT: RESOLVES                      0
#   VERDICT: NEEDS CHANGES (USE/keywords)  2  — the lines emerge proposed follow
#   VERDICT: UNSATISFIABLE                 1  — emerge's reason follows
#
# Nothing is fetched, built or merged: emerge runs with --pretend.
set -euo pipefail
PR_PROG=pretend-resolve
# shellcheck source=scripts/lib/portage-root.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/portage-root.sh"

usage() { sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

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
    for a in "${ATOMS[@]}"; do USES+=("$a python_targets_$TARGET"); done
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
if (( rc != 0 )); then
    echo "pretend-resolve: emerge exited $rc. Reason:"
    grep -E '^(emerge: there are no|!!! |\(dependency required by|.*masked by:)' "$LOG" | head -15 | sed 's/^/  /' || true
    echo "VERDICT: UNSATISFIABLE"
    exit 1
fi
if [[ -n "$TARGET" ]]; then
    UNSUP=()
    for a in "${ATOMS[@]}"; do
        cp=$(sed -E 's/^[<>=~!]+//; s/:.*$//; s/\[.*$//; s/-[0-9][^/]*$//' <<<"$a")
        line=$(grep -E "^\[(ebuild|binary)[^]]*\] ${cp//+/\\+}-[0-9]" "$LOG" | head -1 || true)
        [[ -n "$line" ]] || continue
        grep -qE "PYTHON_TARGETS=\"([^\"]* )?\*?${TARGET}\*?( |\")" <<<"$line" || UNSUP+=("$a")
    done
    if (( ${#UNSUP[@]} > 0 )); then
        echo "pretend-resolve: UNSUPPORTED — ${TARGET} is not in the PYTHON_COMPAT of: ${UNSUP[*]}"
        echo "VERDICT: UNSATISFIABLE"
        exit 1
    fi
fi
if grep -qE 'The following (USE|keyword|license|mask) changes are necessary' "$LOG"; then
    echo "pretend-resolve: emerge proposes:"
    sed -n '/The following .* changes are necessary/,/^$/p' "$LOG" | grep -E '^[>=<~]?[A-Za-z0-9]' | head -30 | sed 's/^/  /' || true
    echo "VERDICT: NEEDS CHANGES (USE/keywords)"
    exit 2
fi
echo "VERDICT: RESOLVES"
