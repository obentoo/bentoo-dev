#!/usr/bin/env bash
# prove-build.sh — run an ebuild's phases up to a chosen one, without root and
# without merging anything, against the checkout the ebuild lives in.
#
# Usage:
#   prove-build.sh <ebuild> [--until=unpack|prepare|configure|compile|install]
#                  [--path DIR]... [--use "FLAGS"] [--distdir DIR]
#                  [--workdir DIR] [--keep] [--dry-run]
#
#   --until    last phase to run (default: compile). `install` stops at the
#              image in ${D}; nothing is ever merged to /.
#   --path     prepend DIR to PATH inside the ebuild environment, via the
#              private bashrc (PATH=… on the command line never reaches it)
#   --use      USE for this package only (written to the private package.use)
#   --distdir  where distfiles go (default: the system DISTDIR when writable,
#              else a private one)
#   --workdir  parent of the private work dir (default: /var/tmp — keep it off
#              tmpfs-sized /tmp for big builds)
#   --keep     keep the work dir after a PASS (it is always kept after a FAIL)
#   --dry-run  build the private config root, print it, run nothing
#
# What it sets up (scripts/lib/portage-root.sh): a private PORTAGE_CONFIGROOT
# that symlinks /etc/portage except make.conf/bashrc/repos.conf/make.profile;
# repos.conf maps the ebuild's repo to its checkout; make.conf adds
# FEATURES="-userpriv -usersandbox -userfetch -usersync unprivileged", the
# caller as PORTAGE_USERNAME/GRPNAME/INST_UID/INST_GID, and a private
# PORTAGE_TMPDIR and PKGDIR. Always runs `ebuild … clean <phase>`: without
# clean, Portage resumes the saved environment and re-reads nothing.
#
# Verdict (last line): `VERDICT: PASS — STOPPED AT <phase> — not merged` or
# `VERDICT: FAIL in <phase> — not merged`. A PASS below install says nothing
# about src_install; an unprivileged image records the caller's uid/gid.
# Exit: the ebuild(1) exit status (0 = PASS); 1 = usage.
set -euo pipefail
PR_PROG=prove-build
# shellcheck source=scripts/lib/portage-root.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/portage-root.sh"

usage() { sed -n '2,34p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

UNTIL=compile KEEP=0 DRY=0 EB="" USEFLAGS="" WORKPARENT="${BENTOO_DEV_WORKDIR:-/var/tmp}"
PATHS=()
while (( $# )); do
    case "$1" in
        -h|--help) usage 0 ;;
        --until=*) UNTIL="${1#*=}" ;;
        --until) UNTIL="${2:?}"; shift ;;
        --path=*) PATHS+=("$(realpath -m -- "${1#*=}")") ;;
        --path) PATHS+=("$(realpath -m -- "${2:?}")"); shift ;;
        --use=*) USEFLAGS="${1#*=}" ;;
        --use) USEFLAGS="${2:?}"; shift ;;
        --distdir=*) export PR_DISTDIR="${1#*=}" ;;
        --distdir) export PR_DISTDIR="${2:?}"; shift ;;
        --workdir=*) WORKPARENT="${1#*=}" ;;
        --workdir) WORKPARENT="${2:?}"; shift ;;
        --keep) KEEP=1 ;;
        --dry-run) DRY=1 ;;
        -*) pr_die "unknown option: $1" ;;
        *) [[ -z "$EB" ]] || pr_die "one ebuild at a time"; EB="$1" ;;
    esac
    shift
done
[[ -n "$EB" ]] || usage 1
case "$UNTIL" in unpack|prepare|configure|compile|install) ;; *) pr_die "--until must be unpack|prepare|configure|compile|install" ;; esac
[[ -f "$EB" && "$EB" == *.ebuild ]] || pr_die "not an ebuild: $EB"
EB=$(realpath -- "$EB")
ROOT=$(pr_overlay_root "$EB") || pr_die "$EB is not inside an overlay (no profiles/repo_name + metadata/layout.conf)"
PKGDIR_=$(dirname -- "$EB")
CPV="$(basename -- "$(dirname -- "$PKGDIR_")")/$(basename -- "$EB" .ebuild)"
CP="$(basename -- "$(dirname -- "$PKGDIR_")")/$(basename -- "$PKGDIR_")"

mkdir -p "$WORKPARENT"
WORK=$(mktemp -d "$WORKPARENT/bentoo-dev-prove.XXXXXX")
CR=$(pr_make_root "$WORK" "$ROOT" ${PATHS[@]+"${PATHS[@]}"})
if [[ -n "$USEFLAGS" ]]; then
    pu="$CR/etc/portage/package.use"
    # Keep the system package.use entries, add ours last.
    if [[ -L "$pu" ]]; then
        target=$(readlink -f -- "$pu"); rm -f -- "$pu"; mkdir -p "$pu"
        if [[ -d "$target" ]]; then
            for f in "$target"/*; do [[ -e "$f" ]] && ln -s -- "$f" "$pu/"; done
        elif [[ -f "$target" ]]; then
            ln -s -- "$target" "$pu/00-system"
        fi
    fi
    mkdir -p "$pu"
    printf '%s %s\n' "$CP" "$USEFLAGS" > "$pu/zz-bentoo-dev"
fi

echo "prove-build: $CPV from $ROOT"
echo "prove-build: private config root $CR (work dir $WORK)"
if (( DRY )); then
    echo "prove-build: dry run — would run: PORTAGE_CONFIGROOT=$CR ebuild $EB clean $UNTIL"
    exit 0
fi
command -v ebuild >/dev/null 2>&1 || pr_die "ebuild(1) not found (sys-apps/portage)"

LOG="$WORK/build.log"
set +e
PORTAGE_CONFIGROOT="$CR" ebuild "$EB" clean "$UNTIL" 2>&1 | tee "$LOG"
rc=${PIPESTATUS[0]}
set -e

# The last phase marker the log reached.
REACHED=none
while IFS= read -r line; do
    case "$line" in
        '>>> Source unpacked'*) REACHED=unpack ;;
        '>>> Source prepared'*) REACHED=prepare ;;
        '>>> Source configured'*) REACHED=configure ;;
        '>>> Source compiled'*) REACHED=compile ;;
        '>>> Completed installing'*) REACHED=install ;;
    esac
done < <(sed 's/\x1b\[[0-9;]*m//g' "$LOG")

echo
if (( rc == 0 )); then
    note=""
    [[ "$UNTIL" != install ]] && note=" (src_install not run: this proves nothing about installing)"
    echo "prove-build: log $LOG"
    if (( KEEP )); then
        echo "prove-build: work dir kept: $WORK"
    else
        rm -rf -- "$WORK/tmp"
        echo "prove-build: build dir removed (--keep keeps it); log kept in $WORK"
    fi
    echo "VERDICT: PASS — STOPPED AT ${UNTIL} — not merged${note}"
else
    failed=$(sed 's/\x1b\[[0-9;]*m//g' "$LOG" | grep -oE 'failed \([a-z]+ phase\)' | tail -1 | grep -oE '\([a-z]+' | tr -d '(' || true)
    echo "prove-build: log $LOG (work dir kept: $WORK)"
    echo "VERDICT: FAIL in ${failed:-unknown phase} (last completed: ${REACHED}) — not merged"
fi
exit "$rc"
