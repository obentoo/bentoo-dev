#!/usr/bin/env bash
# verify-distfile.sh — prove each SRC_URI of an ebuild serves the exact bytes
# its Manifest records: GET every URI (never trust HEAD), compare size,
# BLAKE2B and SHA512, and report 404s, geo-redirects and mismatches.
#
# Usage:
#   verify-distfile.sh [--timeout SECS] [--keep DIR] <ebuild|Manifest> [distfile]
#
#   <ebuild>    checks that ebuild's distfiles
#   <Manifest>  checks the distfiles of every ebuild in that package dir
#   [distfile]  only this one
#   --timeout   per-download limit (default: 600)
#   --keep DIR  keep the downloaded files in DIR (default: a temp dir, removed)
#
# Per URI: `OK`, `HTTP <code>` (with the final URL when a redirect moved it to
# another host), `SIZE MISMATCH`, `BLAKE2B MISMATCH`, `SHA512 MISMATCH`, or
# `NOT IN MANIFEST`. When a distfile has no good URI, fallback URIs are
# suggested: the Gentoo distfiles mirror path (filename-hash layout) and the
# redirect target's host.
#
# Why GET: a HEAD (curl -I) answered 200 from a CDN edge or a geo-redirector
# while the real download 404ed on the mirror it was sent to, or returned a
# stale copy with another hash. Only the downloaded bytes prove the URI.
#
# Exit: 0 every distfile has a URI that matches; 1 one does not; 2 usage.
set -euo pipefail
PR_PROG=verify-distfile
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/portage-root.sh
. "$SELF_DIR/lib/portage-root.sh"

usage() { sed -n '2,24p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

TIMEOUT=600 KEEP="" TARGET="" ONLY=""
while (( $# )); do
    case "$1" in
        -h|--help) usage 0 ;;
        --timeout) TIMEOUT="${2:?}"; shift ;;
        --timeout=*) TIMEOUT="${1#*=}" ;;
        --keep) KEEP="${2:?}"; shift ;;
        --keep=*) KEEP="${1#*=}" ;;
        -*) echo "verify-distfile: unknown option: $1" >&2; exit 2 ;;
        *) if [[ -z "$TARGET" ]]; then TARGET="$1"; elif [[ -z "$ONLY" ]]; then ONLY="$1"; else usage 2; fi ;;
    esac
    shift
done
[[ -n "$TARGET" && -f "$TARGET" ]] || usage 2
command -v curl >/dev/null 2>&1 || { echo "verify-distfile: curl not found" >&2; exit 2; }

TARGET=$(realpath -- "$TARGET")
PKGDIR=$(dirname -- "$TARGET")
MANIFEST="$PKGDIR/Manifest"
EBUILDS=()
if [[ "$TARGET" == *.ebuild ]]; then
    EBUILDS=("$TARGET")
else
    mapfile -t EBUILDS < <(find "$PKGDIR" -maxdepth 1 -name '*.ebuild' | sort -V)
fi
(( ${#EBUILDS[@]} > 0 )) || { echo "verify-distfile: no ebuild in $PKGDIR" >&2; exit 2; }
[[ -f "$MANIFEST" ]] || echo "verify-distfile: warning: no Manifest in $PKGDIR; hashes cannot be checked" >&2

WORK=$(mktemp -d "${TMPDIR:-/tmp}/bentoo-dev-distfile.XXXXXX")
trap 'rm -rf -- "$WORK"' EXIT
DL="${KEEP:-$WORK/dl}"
mkdir -p "$DL"

# The fetch map: "<distfile> <uri>" lines. BENTOO_DEV_FETCHMAP_FILE replaces
# the Portage query (tests; or a hand-written map when Portage is absent).
MAP="$WORK/fetchmap"
if [[ -n "${BENTOO_DEV_FETCHMAP_FILE:-}" ]]; then
    cp -- "$BENTOO_DEV_FETCHMAP_FILE" "$MAP"
else
    ROOT=$(pr_overlay_root "${EBUILDS[0]}") || { echo "verify-distfile: not inside an overlay" >&2; exit 2; }
    CR=$(pr_make_root "$WORK" "$ROOT")
    PORTAGE_CONFIGROOT="$CR" python3 -I "$SELF_DIR/lib/fetchmap.py" "${EBUILDS[@]}" > "$MAP" \
        || { echo "verify-distfile: could not compute SRC_URI (see above)" >&2; exit 2; }
fi
[[ -n "$ONLY" ]] && { grep -E "^${ONLY//./\\.} " "$MAP" > "$MAP.only" || true; mv -f -- "$MAP.only" "$MAP"; }
[[ -s "$MAP" ]] || { echo "verify-distfile: no distfiles to check${ONLY:+ (no SRC_URI entry named $ONLY)}"; exit 0; }

host_of() { sed -E 's#^[a-z]+://([^/]+).*#\1#' <<<"$1"; }

# gentoo_mirror_uri <file> -> the distfiles.gentoo.org path (filename-hash
# layout: first byte of the BLAKE2B of the file NAME, in hex).
gentoo_mirror_uri() {
    local h
    h=$(printf '%s' "$1" | b2sum | cut -c1-2)
    printf 'https://distfiles.gentoo.org/distfiles/%s/%s' "$h" "$1"
}

BAD=0
declare -A SEEN_FILE=()
mapfile -t FILES < <(cut -d' ' -f1 "$MAP" | awk '!s[$0]++')
for f in "${FILES[@]}"; do
    [[ -z "${SEEN_FILE[$f]+x}" ]] || continue
    SEEN_FILE["$f"]=1
    entry=$(grep -E "^DIST ${f//./\\.} " "$MANIFEST" 2>/dev/null | head -1 || true)
    want_size="" want_b2="" want_sha=""
    if [[ -n "$entry" ]]; then
        want_size=$(awk '{print $3}' <<<"$entry")
        want_b2=$(awk '{for (i=4;i<NF;i++) if ($i=="BLAKE2B") print $(i+1)}' <<<"$entry")
        want_sha=$(awk '{for (i=4;i<NF;i++) if ($i=="SHA512") print $(i+1)}' <<<"$entry")
    fi
    echo "== $f${entry:+ (Manifest: $want_size bytes)}"
    good=0 redirect_hosts=()
    while IFS= read -r uri; do
        out="$DL/$f.part"
        rm -f -- "$out"
        meta=$(curl -sS -L --max-time "$TIMEOUT" -o "$out" \
            -w '%{http_code} %{url_effective}' -- "$uri" 2>"$WORK/curl.err") || true
        code=${meta%% *}; final=${meta#* }
        moved=""
        [[ -n "$final" && "$(host_of "$final")" != "$(host_of "$uri")" ]] && moved=" -> $final"
        [[ -n "$moved" ]] && redirect_hosts+=("$(host_of "$final")")
        if [[ "$code" != 200 ]]; then
            reason="HTTP ${code:-000}"
            [[ "$code" == 000 || -z "$code" ]] && reason="NO RESPONSE ($(head -c 120 "$WORK/curl.err" | tr '\n' ' '))"
            echo "  FAIL $reason  $uri$moved"
            continue
        fi
        size=$(stat -c %s -- "$out")
        if [[ -z "$entry" ]]; then
            echo "  NOT IN MANIFEST ($size bytes downloaded)  $uri$moved"
            continue
        fi
        if [[ "$size" != "$want_size" ]]; then
            echo "  FAIL SIZE MISMATCH (got $size, Manifest $want_size)  $uri$moved"; continue
        fi
        if [[ -n "$want_b2" && "$(b2sum -- "$out" | cut -d' ' -f1)" != "$want_b2" ]]; then
            echo "  FAIL BLAKE2B MISMATCH  $uri$moved"; continue
        fi
        if [[ -n "$want_sha" && "$(sha512sum -- "$out" | cut -d' ' -f1)" != "$want_sha" ]]; then
            echo "  FAIL SHA512 MISMATCH  $uri$moved"; continue
        fi
        echo "  OK  $uri$moved"
        good=1
        [[ -n "$KEEP" ]] && mv -f -- "$out" "$DL/$f"
    done < <(awk -v f="$f" '$1 == f { print $2 }' "$MAP")
    rm -f -- "$DL/$f.part"
    if (( ! good )); then
        BAD=1
        echo "  no URI serves the Manifest's bytes. Fallbacks to try (add as extra SRC_URI entries; Portage tries them in order):"
        echo "    $(gentoo_mirror_uri "$f")   (Gentoo mirror; only if ::gentoo ships the same file)"
        for h in ${redirect_hosts[@]+"${redirect_hosts[@]}"}; do
            echo "    a non-redirecting URI on the origin, or a fixed mirror instead of the redirector (was sent to $h)"
        done
    fi
done
echo
if (( BAD )); then
    echo "VERDICT: FAIL — at least one distfile has no URI matching the Manifest"
    exit 1
fi
echo "VERDICT: PASS — every distfile downloaded with GET and matched size + hashes"
