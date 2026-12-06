#!/usr/bin/env bash
# python-compat.sh — print an ebuild's PYTHON_COMPAT with bash brace ranges
# expanded, or list the ebuilds that lack a given target (the candidate search
# of the `compat` intent).
#
# Usage:
#   python-compat.sh <ebuild|dir>...                      # "<ebuild> <impl> <impl>…"
#   python-compat.sh --missing <impl> [--latest] <ebuild|dir>...
#
#   <dir>        searched for */*/*.ebuild (an overlay root) or *.ebuild
#   --missing    print only ebuilds whose expanded PYTHON_COMPAT lacks <impl>
#   --latest     per package, only the highest non-live (non-9999) version
#
# Why: `grep -L python3_15` reports every ebuild written as
# `PYTHON_COMPAT=( python3_{12..15} )` as a false candidate. Ranges
# (`{12..15}`), lists (`{14,15}`, `{t,}`) and combinations
# (`python3_{14..15}{t,}`) are expanded here WITHOUT eval — the ebuild text is
# never executed. Ebuilds with no PYTHON_COMPAT are skipped.
# Exit: 0; 2 on usage errors.
set -euo pipefail

usage() { sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

MISSING="" LATEST=0
PATHS=()
while (( $# )); do
    case "$1" in
        -h|--help) usage 0 ;;
        --missing) MISSING="${2:?--missing needs an implementation}"; shift ;;
        --missing=*) MISSING="${1#*=}" ;;
        --latest) LATEST=1 ;;
        -*) echo "python-compat: unknown option: $1" >&2; exit 2 ;;
        *) PATHS+=("$1") ;;
    esac
    shift
done
(( ${#PATHS[@]} > 0 )) || usage 2

# expand <word> -> one expansion per line. Handles the first {…} group and
# recurses on the result, so several groups multiply out.
expand() {
    local w="$1" pre body post a b i item
    if [[ ! "$w" =~ ^([^{]*)\{([^{}]*)\}(.*)$ ]]; then
        printf '%s\n' "$w"
        return
    fi
    pre="${BASH_REMATCH[1]}" body="${BASH_REMATCH[2]}" post="${BASH_REMATCH[3]}"
    if [[ "$body" =~ ^([0-9]+)\.\.([0-9]+)$ ]]; then
        a=$((10#${BASH_REMATCH[1]})) b=$((10#${BASH_REMATCH[2]}))
        if (( a <= b )); then
            for (( i = a; i <= b; i++ )); do expand "$pre$i$post"; done
        else
            for (( i = a; i >= b; i-- )); do expand "$pre$i$post"; done
        fi
    elif [[ "$body" == *,* ]]; then
        local -a items
        IFS=, read -ra items <<<"$body"
        [[ "$body" == *, ]] && items+=("")
        for item in "${items[@]}"; do expand "$pre$item$post"; done
    else
        # Not a brace expansion for bash either: keep the braces literally.
        printf '%s\n' "$pre{$body}$post"
    fi
}

# compat_of <ebuild> -> expanded implementations, one per line (none: no output)
compat_of() {
    local raw w
    raw=$(awk '
        f { print; if (index($0, ")")) exit; next }
        /^[[:space:]]*PYTHON_COMPAT=\(/ { sub(/^[^(]*\(/, ""); print; if (index($0, ")")) exit; f = 1 }' "$1")
    raw="${raw%%)*}"
    for w in $raw; do
        [[ "$w" =~ ^[A-Za-z0-9_{},.]+$ ]] || continue
        expand "$w"
    done
}

mapfile -t EBUILDS < <(
    for p in "${PATHS[@]}"; do
        if [[ -d "$p" ]]; then
            find "$p" -mindepth 1 -maxdepth 3 -name '*.ebuild' -type f
        else
            printf '%s\n' "$p"
        fi
    done | sort -u)

if (( LATEST )); then
    mapfile -t EBUILDS < <(printf '%s\n' "${EBUILDS[@]}" | grep -v -- '-9999\(-r[0-9]*\)\?\.ebuild$' \
        | awk '{ d = $0; sub(/\/[^\/]*$/, "", d); print d "\t" $0 }' | sort -t$'\t' -k1,1 -k2,2V \
        | awk -F'\t' '{ last[$1] = $2 } END { for (d in last) print last[d] }' | sort)
fi

for eb in ${EBUILDS[@]+"${EBUILDS[@]}"}; do
    [[ -f "$eb" ]] || continue
    mapfile -t impls < <(compat_of "$eb")
    (( ${#impls[@]} > 0 )) || continue
    if [[ -n "$MISSING" ]]; then
        [[ " ${impls[*]} " == *" $MISSING "* ]] || printf '%s\n' "$eb"
    else
        printf '%s %s\n' "$eb" "${impls[*]}"
    fi
done
