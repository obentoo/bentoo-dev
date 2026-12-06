#!/usr/bin/env bash
# refresh-crates.sh — after a bump, check that a Rust ebuild's CRATES (and
# GIT_CRATES) match the NEW source's Cargo.lock, or that a Go ebuild's
# vendor/deps tarball still matches its go.sum; regenerate CRATES with
# pycargoebuild when asked.
#
# Usage:
#   refresh-crates.sh [--apply] [--srcdir DIR] [--distdir DIR] <ebuild>
#
#   --srcdir DIR  an already extracted source tree (skips the download)
#   --distdir DIR where the main tarball is looked for / downloaded (default:
#                 the system DISTDIR when writable, else a private dir)
#   --apply       Rust: run `pycargoebuild -i <ebuild> <dir-with-Cargo.lock>`
#                 (in place: CRATES, GIT_CRATES and crate LICENSE+= only),
#                 then re-check. Needs the EXTRACTED source dir, which is why
#                 this script unpacks it; pycargoebuild cannot read a tarball.
#
# Only the main source tarball is fetched (GET), never the crates: the stale
# list is exactly what cannot be trusted. Nothing is merged or built.
#
# Exit: 0 up to date (or refreshed), 3 stale / new vendor tarball needed,
#       1 error, 2 usage or not a Cargo/Go ebuild.
set -euo pipefail
PR_PROG=refresh-crates
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/portage-root.sh
. "$SELF_DIR/lib/portage-root.sh"

usage() { sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

APPLY=0 SRCDIR="" EB=""
while (( $# )); do
    case "$1" in
        -h|--help) usage 0 ;;
        --apply) APPLY=1 ;;
        --srcdir) SRCDIR="${2:?}"; shift ;;
        --srcdir=*) SRCDIR="${1#*=}" ;;
        --distdir) export PR_DISTDIR="${2:?}"; shift ;;
        --distdir=*) export PR_DISTDIR="${1#*=}" ;;
        -*) echo "refresh-crates: unknown option: $1" >&2; exit 2 ;;
        *) [[ -z "$EB" ]] || usage 2; EB="$1" ;;
    esac
    shift
done
[[ -n "$EB" && -f "$EB" && "$EB" == *.ebuild ]] || usage 2
EB=$(realpath -- "$EB")

INHERITS=$(sed -nE 's/^[[:space:]]*inherit[[:space:]]+//p' "$EB" | tr '\n' ' ')
KIND=""
[[ " $INHERITS " == *" cargo "* ]] && KIND=rust
[[ " $INHERITS " == *" go-module "* ]] && KIND=${KIND:-go}
[[ -n "$KIND" ]] || { echo "refresh-crates: $(basename -- "$EB") inherits neither cargo nor go-module; nothing to refresh"; exit 2; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/bentoo-dev-crates.XXXXXX")
trap 'rm -rf -- "$WORK"' EXIT

# fetch_and_unpack <ebuild> <dest> -> extracts the ebuild's main source
# tarball(s) into <dest>. "Main" = every distfile that is not a crate, a crate
# tarball, or a vendor/deps tarball.
fetch_and_unpack() {
    local eb="$1" dest="$2" map="$WORK/map.$RANDOM" distdir root f uri got
    if [[ -n "${BENTOO_DEV_FETCHMAP_FILE:-}" ]]; then
        cp -- "$BENTOO_DEV_FETCHMAP_FILE" "$map"
        distdir="${PR_DISTDIR:-$WORK/distfiles}"
    else
        root=$(pr_overlay_root "$eb") || { echo "refresh-crates: not inside an overlay" >&2; return 1; }
        local cr
        cr=$(pr_make_root "$WORK/root.$RANDOM" "$root")
        distdir=$(sed -nE 's/^DISTDIR="(.*)"$/\1/p' "$cr/etc/portage/make.conf")
        PORTAGE_CONFIGROOT="$cr" python3 -I "$SELF_DIR/lib/fetchmap.py" "$eb" > "$map" || return 1
    fi
    mkdir -p "$distdir" "$dest"
    got=0
    while IFS= read -r f; do
        [[ -f "$distdir/$f" && -s "$distdir/$f" ]] || {
            uri=$(awk -v f="$f" '$1 == f { print $2; exit }' "$map")
            echo "refresh-crates: GET $uri" >&2
            if ! curl -sSfL --max-time 900 -o "$distdir/$f.part" -- "$uri"; then
                rm -f -- "$distdir/$f.part"
                echo "refresh-crates: download failed: $uri" >&2
                return 1
            fi
            mv -f -- "$distdir/$f.part" "$distdir/$f"
        }
        case "$f" in
            *.tar*|*.tgz|*.tbz2|*.txz) tar -xf "$distdir/$f" -C "$dest" ;;
            *.zip) (cd "$dest" && unzip -q "$distdir/$f") ;;
            *) continue ;;
        esac
        got=1
    done < <(cut -d' ' -f1 "$map" | awk '!s[$0]++' \
        | grep -vE '\.crate$|-crates\.tar|-vendor\.tar|-deps\.tar|-modcache\.tar' || true)
    (( got )) || { echo "refresh-crates: no main source tarball in SRC_URI" >&2; return 1; }
}

if [[ -z "$SRCDIR" ]]; then
    SRCDIR="$WORK/src"
    fetch_and_unpack "$EB" "$SRCDIR" || exit 1
fi
[[ -d "$SRCDIR" ]] || { echo "refresh-crates: no such dir: $SRCDIR" >&2; exit 1; }

indent() { sed 's/^/    /'; }

# topmost <name> <dir> -> the shallowest file named <name> under <dir>
topmost() {
    find "$2" -maxdepth 4 -name "$1" -type f -printf '%d %p\n' 2>/dev/null | sort -n | head -1 | cut -d' ' -f2-
}

# ---------------------------------------------------------------- Rust ------
crates_of_lock() {   # registry crates as name@version
    awk '
        /^\[\[package\]\]/ { n = ""; v = "" }
        /^name = /    { n = $3; gsub(/"/, "", n) }
        /^version = / { v = $3; gsub(/"/, "", v) }
        /^source = "(registry|sparse)\+/ { print n "@" v }' "$1" | sort -u
}
git_sources_of_lock() {   # repo#commit of git dependencies
    sed -nE 's/^source = "git\+([^?#"]+)[^#"]*#([0-9a-f]{7,40})"/\1 \2/p' "$1" | sort -u
}
crates_of_ebuild() {
    awk '
        !f && /^CRATES="/ { f = 1; sub(/^CRATES="/, "") }
        f { line = $0; if (index(line, "\"")) { sub(/".*/, "", line); f = 0; print line; exit } print line }' "$1" \
        | grep -oE '[A-Za-z0-9_-]+@[0-9][A-Za-z0-9.+_-]*' | sort -u
}

check_rust() {
    local lock missing extra gitmiss repo commit
    lock=$(topmost Cargo.lock "$SRCDIR")
    [[ -n "$lock" ]] || { echo "refresh-crates: no Cargo.lock in $SRCDIR"; return 1; }
    if ! grep -qE '^CRATES="' "$EB"; then
        if grep -qE -- '-crates\.tar' "$EB"; then
            echo "refresh-crates: $(basename -- "$EB") ships a crate TARBALL, not CRATES:"
            echo "  build a new one for this version (pycargoebuild --write-crate-tarball, or cargo vendor) and upload it."
            return 3
        fi
        echo "refresh-crates: no CRATES= in $(basename -- "$EB")"
        return 1
    fi
    missing=$(comm -23 <(crates_of_lock "$lock") <(crates_of_ebuild "$EB"))
    extra=$(comm -13 <(crates_of_lock "$lock") <(crates_of_ebuild "$EB"))
    gitmiss=""
    while read -r repo commit; do
        [[ -n "$repo" ]] || continue
        grep -qF -- "${commit:0:12}" "$EB" || gitmiss+="  ${repo} @ ${commit}"$'\n'
    done < <(git_sources_of_lock "$lock")
    echo "refresh-crates: Cargo.lock: ${lock#"$SRCDIR"/}"
    echo "  lock: $(crates_of_lock "$lock" | wc -l) registry crate(s); CRATES: $(crates_of_ebuild "$EB" | wc -l)"
    if [[ -z "$missing" && -z "$extra" && -z "$gitmiss" ]]; then
        echo "VERDICT: UP TO DATE — CRATES matches Cargo.lock"
        return 0
    fi
    [[ -n "$missing" ]] && { echo "  missing from CRATES ($(wc -l <<<"$missing")):"; indent <<<"$missing" | head -40; }
    [[ -n "$extra" ]] && { echo "  in CRATES but not in the lock ($(wc -l <<<"$extra")):"; indent <<<"$extra" | head -40; }
    [[ -n "$gitmiss" ]] && { echo "  git dependencies whose commit is not in the ebuild (GIT_CRATES):"; printf '%s' "$gitmiss"; }
    echo "VERDICT: STALE — CRATES does not match the new Cargo.lock"
    return 3
}

if [[ "$KIND" == rust ]]; then
    rc=0
    check_rust || rc=$?
    (( rc == 3 )) || exit "$rc"
    if (( ! APPLY )); then
        echo "refresh-crates: re-run with --apply to rewrite CRATES with pycargoebuild"
        exit 3
    fi
    PCE_BIN="${BENTOO_DEV_PYCARGOEBUILD:-pycargoebuild}"
    if ! command -v "$PCE_BIN" >/dev/null 2>&1; then
        echo "refresh-crates: pycargoebuild not found (dev-util/pycargoebuild). Fix by hand: add the missing"
        echo "  name@version lines above to CRATES (ASCII order), drop the extra ones, then refresh the Manifest."
        exit 3
    fi
    lockdir=$(dirname -- "$(topmost Cargo.lock "$SRCDIR")")
    # crates.io answers 403 to wget's default User-Agent, and the failed
    # request leaves a 0-byte .crate behind that later runs trust.
    printf 'user_agent = pycargoebuild (bentoo-dev refresh-crates)\n' > "$WORK/wgetrc"
    PCE=("$PCE_BIN" -M -i "$EB")
    [[ -n "${PR_DISTDIR:-}" ]] && PCE+=(-d "$PR_DISTDIR")
    echo "refresh-crates: ${PCE[*]} $lockdir"
    WGETRC="$WORK/wgetrc" "${PCE[@]}" "$lockdir" || { echo "refresh-crates: pycargoebuild failed" >&2; exit 1; }
    rc=0
    check_rust || rc=$?
    (( rc == 0 )) && echo "refresh-crates: now refresh the Manifest: cd <overlay> && pkgdev manifest <cat/pkg>"
    exit "$rc"
fi

# ------------------------------------------------------------------ Go ------
GOSUM=$(topmost go.sum "$SRCDIR")
[[ -n "$GOSUM" ]] || { echo "refresh-crates: no go.sum in $SRCDIR"; exit 1; }
echo "refresh-crates: go.sum: ${GOSUM#"$SRCDIR"/} ($(grep -c . "$GOSUM") line(s))"
if grep -qE '^EGO_SUM=\(' "$EB"; then
    missing=$(comm -23 <(awk '{print $1" "$2}' "$GOSUM" | sed 's#/go.mod##' | sort -u) \
                       <(sed -n '/^EGO_SUM=(/,/^)/p' "$EB" | grep -oE '"[^"]+"' | tr -d '"' | sed 's#/go.mod##' | sort -u))
    if [[ -z "$missing" ]]; then echo "VERDICT: UP TO DATE — EGO_SUM covers go.sum"; exit 0; fi
    echo "  go.sum entries missing from EGO_SUM: $(wc -l <<<"$missing")"
    indent <<<"$missing" | head -20
    echo "VERDICT: STALE — regenerate EGO_SUM (or move to a deps tarball)"
    exit 3
fi
DEPS=$(grep -oE '[^[:space:]"/]+-(deps|vendor|modcache)\.tar\.[a-z0-9]+' "$EB" | head -1 || true)
[[ -n "$DEPS" ]] || { echo "refresh-crates: no EGO_SUM and no deps/vendor tarball in SRC_URI; vendored in the source?"; exit 0; }
echo "  vendor/deps tarball in SRC_URI: $DEPS"

# go_requires <go.mod> -> "module version" of every require (direct + indirect)
go_requires() {
    awk '
        /^require[[:space:]]*\(/ { b = 1; next }
        b && /^\)/ { b = 0; next }
        b && NF >= 2 && $1 !~ /^\/\// { print $1, $2; next }
        /^require[[:space:]]+[^(]/ { print $2, $3 }' "$1" | sort -u
}
# A vendor tarball already in the distdir can be checked directly: every
# go.mod require must appear in its vendor/modules.txt.
base=$(basename -- "$EB" .ebuild)
pn=$(basename -- "$(dirname -- "$EB")")
pv=${base#"$pn"-}; pv=${pv%-r[0-9]*}
depsfile=${DEPS//"\${P}"/$pn-$pv}; depsfile=${depsfile//"\${PN}"/$pn}; depsfile=${depsfile//"\${PV}"/$pv}
for dd in "${PR_DISTDIR:-}" "$(portageq envvar DISTDIR 2>/dev/null || true)"; do
    [[ -n "$dd" && -f "$dd/$depsfile" && "$depsfile" == *-vendor.tar* ]] || continue
    modtxt=$(tar -xOf "$dd/$depsfile" --wildcards '*vendor/modules.txt' 2>/dev/null || true)
    [[ -n "$modtxt" ]] || break
    gomod="$(dirname -- "$GOSUM")/go.mod"
    stale=$(comm -23 <(go_requires "$gomod") <(sed -nE 's/^# ([^ ]+) ([^ ]+).*/\1 \2/p' <<<"$modtxt" | sort -u))
    if [[ -z "$stale" ]]; then
        echo "VERDICT: UP TO DATE — $depsfile vendors every go.mod require"
        exit 0
    fi
    echo "  go.mod requires missing from $depsfile vendor/modules.txt: $(wc -l <<<"$stale")"
    indent <<<"$stale" | head -20
    echo "VERDICT: STALE — rebuild $depsfile with \`go mod vendor\` from this source, then refresh the Manifest"
    exit 3
done
# Compare with the previous version's go.sum, when its source is at hand.
PREV=$(find "$(dirname -- "$EB")" -maxdepth 1 -name '*.ebuild' ! -name '*9999*' | sort -V \
    | awk -v me="$EB" '$0 == me { print p; exit } { p = $0 }')
if [[ -z "$PREV" ]]; then
    echo "VERDICT: UNKNOWN — no previous version to compare go.sum with; make sure $DEPS was built from this go.sum"
    exit 3
fi
PREVSRC="$WORK/prev"
if ! fetch_and_unpack "$PREV" "$PREVSRC" 2>/dev/null; then
    echo "VERDICT: UNKNOWN — could not unpack $(basename -- "$PREV") to compare; make sure $DEPS was built from this go.sum"
    exit 3
fi
PREVSUM=$(topmost go.sum "$PREVSRC")
if [[ -n "$PREVSUM" ]] && cmp -s "$GOSUM" "$PREVSUM"; then
    echo "VERDICT: UP TO DATE — go.sum unchanged since $(basename -- "$PREV" .ebuild); the previous deps tarball content still applies (rename it if its name embeds the version)"
    exit 0
fi
echo "  go.sum changed since $(basename -- "$PREV" .ebuild): $(diff <(sort "${PREVSUM:-/dev/null}") <(sort "$GOSUM") | grep -c '^[<>]') line(s) differ"
echo "VERDICT: STALE — build and publish a new $DEPS from this go.sum (go mod download / go mod vendor), then refresh the Manifest"
exit 3
