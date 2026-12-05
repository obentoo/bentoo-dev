#!/usr/bin/env bash
# egencache-checkout.sh — regenerate metadata/md5-cache in a git CHECKOUT, for
# the given packages only, and report (optionally revert) anything egencache
# rewrote outside that scope.
#
# Usage:
#   egencache-checkout.sh [--revert] [--jobs N] [--dry-run] <overlay-path> <cat/pkg>...
#
#   --revert   restore md5-cache / use.local.desc files changed by THIS run
#              outside the given packages (tracked: git checkout; new
#              untracked files: removed). Files already dirty before the run
#              are never touched.
#   --jobs N   egencache --jobs (default: 4)
#   --dry-run  print the repos.conf and the egencache command, run nothing
#
# Why a script: the overlay registered in repos.conf points at the synced copy,
# not the checkout; PORTAGE_CONFIGROOT and PORTAGE_REPOSITORIES are ignored by
# egencache; a repos.conf without the master makes egencache delete entries and
# still exit 0; and even with a package filter it rewrites unrelated entries
# (reordered _eclasses_). Each of those cost a session before this existed.
#
# Exit: 0 done (out-of-scope changes reported or reverted), 1 usage / egencache
# error, 3 out-of-scope changes left in place (without --revert).
set -euo pipefail
PR_PROG=egencache-checkout
# shellcheck source=scripts/lib/portage-root.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/portage-root.sh"

usage() { sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

REVERT=0 JOBS=4 DRY=0
ARGS=()
while (( $# )); do
    case "$1" in
        -h|--help) usage 0 ;;
        --revert) REVERT=1 ;;
        --jobs) JOBS="${2:?--jobs needs a number}"; shift ;;
        --jobs=*) JOBS="${1#*=}" ;;
        --dry-run) DRY=1 ;;
        -*) pr_die "unknown option: $1" ;;
        *) ARGS+=("$1") ;;
    esac
    shift
done
(( ${#ARGS[@]} >= 2 )) || usage 1

ROOT=$(pr_overlay_root "${ARGS[0]}") || pr_die "not an overlay: ${ARGS[0]} (no profiles/repo_name + metadata/layout.conf)"
PKGS=("${ARGS[@]:1}")
for p in "${PKGS[@]}"; do
    [[ "$p" =~ ^[A-Za-z0-9+_.-]+/[A-Za-z0-9+_.-]+$ ]] || pr_die "not a cat/pkg: $p"
    [[ -d "$ROOT/$p" ]] || echo "egencache-checkout: note: $p has no directory in $ROOT (its cache entries will be dropped)" >&2
done
NAME=$(pr_repo_name "$ROOT")
CONF=$(pr_repos_conf "$ROOT")
# A private config root too: the host profile usually lives in the
# registered copy of this repo, and once the repo is redirected to the
# checkout its `:features/...` parents have no owner ("Parent not found").
# egencache ignores PORTAGE_CONFIGROOT but honours --config-root.
WORK=$(mktemp -d "${TMPDIR:-/tmp}/bentoo-dev-egencache.XXXXXX")
LOG="$WORK/egencache.log"
trap 'rm -rf -- "$WORK"' EXIT
CR=$(pr_make_root "$WORK" "$ROOT")
CMD=(egencache --config-root "$CR" --repositories-configuration "$CONF" --repo "$NAME" --update --jobs "$JOBS" "${PKGS[@]}")

if (( DRY )); then
    printf '%s\n' "$CONF"
    printf '\n# command:\negencache --config-root <private> --repositories-configuration "<above>" --repo %s --update --jobs %s %s\n' \
        "$NAME" "$JOBS" "${PKGS[*]}"
    exit 0
fi

command -v egencache >/dev/null 2>&1 || pr_die "egencache not found (app-portage/portage)"
IS_GIT=0
git -C "$ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1 && IS_GIT=1

# status_set -> "XY path" lines for the paths egencache may write.
status_set() {
    git -C "$ROOT" status --porcelain --untracked-files=all -- metadata/md5-cache profiles/use.local.desc 2>/dev/null | sort
}
BEFORE=""
(( IS_GIT )) && BEFORE=$(status_set)

rc=0
"${CMD[@]}" >"$LOG" 2>&1 || rc=$?
# egencache exits 0 on "Unavailable repository" and similar config errors.
if (( rc != 0 )) || grep -qE 'Unavailable repository|!!! |Traceback' "$LOG"; then
    cat "$LOG" >&2
    pr_die "egencache failed (rc=$rc); md5-cache may be partially rewritten — check git status"
fi

echo "egencache-checkout: regenerated md5-cache for ${PKGS[*]} in $ROOT (repo $NAME)"
(( IS_GIT )) || { echo "egencache-checkout: not a git checkout; cannot report collateral changes"; exit 0; }

# in_scope <path> -> 0 when the md5-cache path belongs to a requested package.
in_scope() {
    local path="$1" p cat pn rest
    for p in "${PKGS[@]}"; do
        cat=${p%/*}; pn=${p#*/}
        [[ "$path" == metadata/md5-cache/"$cat"/"$pn"-* ]] || continue
        rest=${path#metadata/md5-cache/"$cat"/"$pn"-}
        # <pn>-<version>: the remainder must start with a digit, so foo does
        # not claim foo-bar-1.0.
        [[ "$rest" =~ ^[0-9] ]] && return 0
    done
    return 1
}

mapfile -t NEW < <(comm -13 <(printf '%s\n' "$BEFORE") <(status_set) | sed '/^$/d')
INSCOPE=() OUT=()
for line in ${NEW[@]+"${NEW[@]}"}; do
    st=${line:0:2}; path=${line:3}
    if in_scope "$path"; then INSCOPE+=("$st $path"); else OUT+=("$st $path"); fi
done
echo "egencache-checkout: ${#INSCOPE[@]} change(s) in scope"
for l in ${INSCOPE[@]+"${INSCOPE[@]}"}; do echo "  $l"; done

(( ${#OUT[@]} == 0 )) && { echo "egencache-checkout: no changes outside scope"; exit 0; }
echo "egencache-checkout: ${#OUT[@]} change(s) OUTSIDE scope:"
for l in "${OUT[@]}"; do echo "  $l"; done
if (( ! REVERT )); then
    echo "egencache-checkout: re-run with --revert to restore them, or restore by hand with git checkout"
    exit 3
fi
for l in "${OUT[@]}"; do
    st=${l:0:2}; path=${l:3}
    if [[ "$st" == '??' ]]; then
        rm -f -- "${ROOT:?}/$path"
    else
        git -C "$ROOT" checkout -q -- "$path"
    fi
done
echo "egencache-checkout: reverted ${#OUT[@]} out-of-scope change(s)"
