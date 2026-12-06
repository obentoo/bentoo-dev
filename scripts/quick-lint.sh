#!/usr/bin/env bash
# Deterministic ebuild linter. Two entry points:
#
#   Hook mode (stdin = hook payload)
#     PostToolUse on Write|Edit  -> target comes from tool_input.file_path
#     PostToolUse on Bash(cp|mv|sed …) -> targets are parsed out of
#       tool_input.command. Without this, the Bash matchers silently no-op and
#       the bump procedure (whose Step 2 is `cp old.ebuild new.ebuild`)
#       runs with no lint at all.
#     Output: hookSpecificOutput.additionalContext, exit 0. PostToolUse cannot
#     block — the write already happened — so findings surface as context.
#
#   CLI mode (paths as arguments)
#     quick-lint.sh [--json] <ebuild> [<ebuild> ...]
#     --json emits a machine-readable report (requires jq). Used by the
#     qa-checker agent so the six mechanical checks below cost zero tokens
#     instead of being re-derived by the model on every ebuild.
#
# Always exits 0: findings are the payload, not a failure of the linter.
set -euo pipefail

# shellcheck source=scripts/lib/hook-common.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/hook-common.sh"

LINT_ERRORS=()
LINT_WARNINGS=()

# eclass_sets <ebuild> <VAR> -> 0 when an inherited eclass (followed through its
# own `inherit` lines) assigns VAR at global scope. qt6-build, kernel-install,
# gstreamer-meson and others set SLOT and/or LICENSE themselves, and flagging
# those ebuilds trained the reader to ignore the check. Eclasses are looked up
# in the ebuild's overlay, then in the gentoo repository.
ECLASS_DIRS=()
eclass_sets() {
    local eb="$1" var="$2" root e f
    local -a queue=() seen=()
    if (( ${#ECLASS_DIRS[@]} == 0 )); then
        root=$(hook_overlay_root "$eb" 2>/dev/null) && [[ -d "$root/eclass" ]] && ECLASS_DIRS+=("$root/eclass")
        ECLASS_DIRS+=("${BENTOO_DEV_GENTOO_REPO:-/var/db/repos/gentoo}/eclass")
    fi
    read -ra queue <<<"$(sed -nE 's/^[[:space:]]*inherit[[:space:]]+//p' "$eb" | tr '\n' ' ')"
    while (( ${#queue[@]} > 0 )); do
        e="${queue[0]}"; queue=("${queue[@]:1}")
        [[ " ${seen[*]-} " == *" $e "* ]] && continue
        seen+=("$e")
        (( ${#seen[@]} > 25 )) && return 1
        for f in "${ECLASS_DIRS[@]/%//$e.eclass}"; do
            [[ -f "$f" ]] || continue
            grep -qE "^[[:space:]]*(${var}\\+?=|: \"?\\$\\{${var}:=)" "$f" && return 0
            read -ra more <<<"$(sed -nE 's/^[[:space:]]*inherit[[:space:]]+//p' "$f" | tr '\n' ' ')"
            queue+=(${more[@]+"${more[@]}"})
            break
        done
    done
    return 1
}

# pinned_partners <ebuild> -> one warning per dependency pinned to this
# ebuild's ${PV} (`~cat/pkg-${PV}`, `=cat/pkg-${PV}*`) whose partner does not
# exist at that version: the overlay has the package but not that version, or
# neither the overlay nor ::gentoo has it. That is the "only one of a pair was
# bumped" shape (mesa without mesa_clc, a library without its bindings), and
# the new version is uninstallable until the partner follows.
pinned_partners() {
    local eb="$1" root pn pv gid dep cp bpn f g
    local -A group_ok=() group_deps=()
    root=$(hook_overlay_root "$eb" 2>/dev/null) || return 0
    pn=$(basename -- "$(dirname -- "$eb")")
    pv=$(basename -- "$eb" .ebuild); pv=${pv#"$pn"-}; pv=${pv%-r[0-9]*}
    [[ "$pv" == *9999* ]] && return 0
    # partner_exists <cat/pkg> -> 0 when the overlay (or, when the overlay does
    # not carry the package at all, ::gentoo) has it at $pv.
    partner_exists() {
        local cp="$1" bpn="${1#*/}" dir="$root/$1" f
        [[ -d "$dir" ]] || dir="${BENTOO_DEV_GENTOO_REPO:-/var/db/repos/gentoo}/$cp"
        for f in "$dir/$bpn-$pv".ebuild "$dir/$bpn-$pv"-r[0-9]*.ebuild; do
            [[ -f "$f" ]] && return 0
        done
        return 1
    }
    # Each pinned atom with the id of the innermost `|| ( … )` group holding
    # it (0 = none): in an any-of group one existing alternative is enough
    # (virtual/dist-kernel lists six kernels, any one will do).
    # shellcheck disable=SC2020  # tr: two sets on purpose, whitespace and quotes
    while read -r gid dep; do
        [[ -n "$dep" ]] || continue
        if [[ "$dep" == "?" ]]; then group_ok[$gid]=1; continue; fi
        cp=${dep#[~=]}; cp=${cp%-\$\{PV\}*}
        bpn=${cp#*/}
        if (( gid == 0 )); then
            partner_exists "$cp" && continue
            if [[ -d "$root/$cp" ]]; then
                echo "Pinned partner ${dep} has no ${bpn}-${pv} in this overlay — bump ${cp} together with ${pn}"
            else
                echo "Pinned partner ${dep} exists neither in this overlay nor in ::gentoo at ${pv}"
            fi
        else
            group_deps[$gid]+="${group_deps[$gid]:+ }${dep}"
            partner_exists "$cp" && group_ok[$gid]=1
        fi
    done < <(grep -v '^[[:space:]]*#' "$eb" | tr -s '[:space:]"' '\n\n' | awk '
        $0 == "||" { anyof = 1; next }
        $0 == "(" { depth++; if (anyof) { gid[depth] = ++n } else { gid[depth] = gid[depth-1] }; anyof = 0; next }
        $0 == ")" { if (depth > 0) depth--; next }
        { anyof = 0 }
        match($0, /^[~=][a-z0-9][a-z0-9+_.-]*\/[A-Za-z0-9+_-]+-\$\{PV\}\*?/) {
            print (gid[depth] + 0), substr($0, RSTART, RLENGTH); next
        }
        # Any other atom inside an any-of group (`${PV%_p*}`, unversioned …)
        # cannot be judged here: assume it satisfies the group.
        gid[depth] && /^[~=<>!]*[a-z0-9][a-z0-9+_.-]*\/[A-Za-z0-9+_-]/ { print gid[depth], "?" }' | sort -u)
    for g in "${!group_deps[@]}"; do
        [[ -n "${group_ok[$g]:-}" ]] && continue
        echo "Pinned any-of group ( ${group_deps[$g]} ): no alternative exists at ${pv}"
    done
}

# lint_ebuild <path> -> populates LINT_ERRORS / LINT_WARNINGS
lint_ebuild() {
    local eb="$1" base body
    LINT_ERRORS=()
    LINT_WARNINGS=()
    base=$(basename -- "$eb")

    grep -q '^EAPI=' "$eb" || LINT_ERRORS+=("Missing EAPI declaration")
    local first
    first=$(head -1 -- "$eb")

    grep -q '^# Copyright' <<<"$first" \
        || LINT_ERRORS+=("Missing copyright header on line 1")

    # PMS: an overridden src_prepare must run `default` or `eapply_user`,
    # otherwise /etc/portage/patches is silently ignored. The check is scoped to
    # the function body — a file-wide grep for "default" is satisfied by any
    # `--enable-default-foo` elsewhere in the ebuild and reports a false pass.
    # An eclass's own `<eclass>_src_prepare` (cmake_src_prepare,
    # distutils-r1_src_prepare, …) runs eapply_user itself — and with cmake,
    # replacing it by `default` is the bug, not the fix.
    if grep -qE '^[[:space:]]*src_prepare\(\)' "$eb"; then
        body=$(awk '/^[[:space:]]*src_prepare\(\)/{f=1} f{print} f&&/^\}[[:space:]]*$/{exit}' "$eb")
        grep -qE '(^|[[:space:];&|])(default|eapply_user|[[:alnum:]_.-]+_src_prepare)([[:space:]]|;|$)' <<<"$body" \
            || LINT_ERRORS+=("src_prepare() overridden without eapply_user, default or an eclass *_src_prepare")
    fi

    # Live ebuilds carry no KEYWORDS at all; a keyworded 9999 is installable by
    # accident on a plain ~arch profile.
    # Templates keyword only the non-9999 branch of an `if [[ ${PV} == 9999 ]]`,
    # so an indented KEYWORDS there is fine; a keyworded live file is not.
    if [[ "$base" == *9999* ]] && grep -qE '^KEYWORDS="[^"]+"' "$eb"; then
        LINT_ERRORS+=("Live ebuild (9999) must have empty KEYWORDS")
    elif [[ "$base" == *9999* ]] && grep -qE '^[[:space:]]+KEYWORDS="[^"]+"' "$eb" \
         && ! grep -qE '^[[:space:]]*if[[:space:]].*(PV|9999)' "$eb"; then
        LINT_ERRORS+=("Live ebuild (9999) sets KEYWORDS outside a PV==9999 conditional")
    fi

    # Copyright year: a stale header is a QA warning, not a build failure.
    if grep -q '^# Copyright' <<<"$first" \
       && ! grep -q "$(date +%Y)" <<<"$first"; then
        LINT_WARNINGS+=("Copyright year does not include $(date +%Y)")
    fi

    local w
    while IFS= read -r w; do
        [[ -n "$w" ]] && LINT_WARNINGS+=("$w")
    done < <(pinned_partners "$eb")

    # SLOT is mandatory in EAPI 8 — there is no implicit default.
    # Assigned anywhere a statement can start: top level, indented inside an
    # `if`, or after `&&` / `||` / `{` (`[[ ${PV} == *9999 ]] && SLOT=live`).
    if ! grep -qE '(^|[;&|{(][[:space:]]*|^[[:space:]]+)SLOT=' "$eb" && ! eclass_sets "$eb" SLOT; then
        LINT_ERRORS+=("Missing SLOT declaration")
    fi

    # LICENSE is mandatory too, except for package classes that install no
    # files: virtual/*, acct-user/*, acct-group/*. Flagging those would train
    # the reader to ignore the check.
    if ! grep -qE '(^|[;&|{(][[:space:]]*|^[[:space:]]+)LICENSE\+?=' "$eb" && ! eclass_sets "$eb" LICENSE; then
        category=$(basename -- "$(dirname -- "$(dirname -- "$(readlink -f -- "$eb")")")")
        case "$category" in
            virtual|acct-user|acct-group) : ;;
            *)
                if grep -qE '^inherit .*\b(acct-user|acct-group)\b' "$eb"; then
                    :
                else
                    LINT_ERRORS+=("Missing LICENSE declaration")
                fi ;;
        esac
    fi
}

# ---------------------------------------------------------------- CLI mode --
if [[ $# -gt 0 || -t 0 ]]; then
    JSON=0
    TARGETS=()
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --json) JSON=1; shift ;;
            -h|--help) sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
            *) TARGETS+=("$1"); shift ;;
        esac
    done

    if (( JSON )) && ! command -v jq >/dev/null 2>&1; then
        echo "quick-lint: --json requires jq" >&2
        exit 0
    fi

    TOTAL_E=0
    TOTAL_W=0
    RESULTS="[]"
    for eb in "${TARGETS[@]}"; do
        [[ -f "$eb" && "$eb" == *.ebuild ]] || continue
        lint_ebuild "$eb"
        TOTAL_E=$(( TOTAL_E + ${#LINT_ERRORS[@]} ))
        TOTAL_W=$(( TOTAL_W + ${#LINT_WARNINGS[@]} ))
        if (( JSON )); then
            RESULTS=$(jq -c \
                --arg f "$eb" \
                --argjson e "$(printf '%s\n' "${LINT_ERRORS[@]+"${LINT_ERRORS[@]}"}" | jq -Rsc 'split("\n")|map(select(length>0))')" \
                --argjson w "$(printf '%s\n' "${LINT_WARNINGS[@]+"${LINT_WARNINGS[@]}"}" | jq -Rsc 'split("\n")|map(select(length>0))')" \
                '. + [{file:$f, errors:$e, warnings:$w}]' <<<"$RESULTS")
        else
            b=$(basename -- "$eb")
            for e in ${LINT_ERRORS[@]+"${LINT_ERRORS[@]}"};   do echo "[ERROR] $b: $e"; done
            for w in ${LINT_WARNINGS[@]+"${LINT_WARNINGS[@]}"}; do echo "[WARNING] $b: $w"; done
        fi
    done

    STATUS=PASS
    (( TOTAL_E > 0 )) && STATUS=FAIL
    if (( JSON )); then
        jq -n --argjson r "$RESULTS" --argjson e "$TOTAL_E" --argjson w "$TOTAL_W" --arg s "$STATUS" \
            '{results:$r, summary:{files:($r|length), errors:$e, warnings:$w, status:$s}}'
    else
        echo "Summary: ${TOTAL_E} error(s), ${TOTAL_W} warning(s) — ${STATUS}"
    fi
    exit 0
fi

# --------------------------------------------------------------- hook mode --
PAYLOAD="$(cat)"
EVENT=$(hook_event_name "$PAYLOAD" "PostToolUse")

mapfile -t TARGETS < <(hook_ebuild_targets "$PAYLOAD")
(( ${#TARGETS[@]} == 0 )) && exit 0

PARTS=()
TOTAL_E=0
TOTAL_W=0
for eb in "${TARGETS[@]}"; do
    lint_ebuild "$eb"
    (( ${#LINT_ERRORS[@]} == 0 && ${#LINT_WARNINGS[@]} == 0 )) && continue
    TOTAL_E=$(( TOTAL_E + ${#LINT_ERRORS[@]} ))
    TOTAL_W=$(( TOTAL_W + ${#LINT_WARNINGS[@]} ))
    part="$(basename -- "$eb"): ${#LINT_ERRORS[@]} error(s), ${#LINT_WARNINGS[@]} warning(s)"
    for e in ${LINT_ERRORS[@]+"${LINT_ERRORS[@]}"};    do part+="; ERROR ${e}"; done
    for w in ${LINT_WARNINGS[@]+"${LINT_WARNINGS[@]}"}; do part+="; WARNING ${w}"; done
    PARTS+=("$part")
done

(( ${#PARTS[@]} == 0 )) && exit 0

CTX="[bentoo-dev quick-lint] $(printf '%s | ' "${PARTS[@]}")"
CTX="${CTX% | }"

hook_emit_context "$EVENT" "$CTX"
(( TOTAL_E > 0 )) && echo "$CTX" >&2

exit 0
