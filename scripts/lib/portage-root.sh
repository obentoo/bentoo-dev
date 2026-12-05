#!/usr/bin/env bash
# Private Portage configuration roots for unprivileged, checkout-aware runs.
# Sourced by egencache-checkout.sh, prove-build.sh, pretend-resolve.sh and
# refresh-crates.sh; never executed.
#
# Why: the overlay registered in /etc/portage/repos.conf usually points at the
# synced copy (/var/db/repos/<name>), not the git checkout being edited, and
# there is no root on the machines this plugin targets. Every helper here
# builds the same thing:
#
#   <work>/root/etc/portage/
#     <every /etc/portage entry>  symlinks, EXCEPT the four files written below
#     make.profile                absolute symlink; moved into the checkout when
#                                 the system profile lives in the redirected repo
#     repos.conf                  a real FILE (emerge ignores a redirect placed
#                                 next to symlinked repos.conf entries): the
#                                 full system config, with `location` of the
#                                 checkout's repo rewritten to the checkout
#     make.conf                   `source /etc/portage/make.conf` + overrides
#     bashrc                      PATH additions (a PATH set on the command line
#                                 never reaches the ebuild environment)
#
# make.conf is never a symlink: writing through one would rewrite the system
# /etc/portage/make.conf (or fail on permissions and silently drop the
# overrides).

# Overridable for tests.
: "${BENTOO_DEV_ETC_PORTAGE:=/etc/portage}"

# pr_die <message>
pr_die() {
    printf '%s: %s\n' "${PR_PROG:-bentoo-dev}" "$1" >&2
    exit "${2:-1}"
}

# pr_overlay_root <path> -> the nearest ancestor (or self) holding both
# profiles/repo_name and metadata/layout.conf.
pr_overlay_root() {
    local d
    d=$(realpath -m -- "$1")
    [[ -d "$d" ]] || d=$(dirname -- "$d")
    while [[ "$d" != / ]]; do
        if [[ -f "$d/profiles/repo_name" && -f "$d/metadata/layout.conf" ]]; then
            printf '%s\n' "$d"
            return 0
        fi
        d=$(dirname -- "$d")
    done
    return 1
}

# pr_repo_name <overlay-root>
pr_repo_name() {
    head -1 -- "$1/profiles/repo_name" | tr -d '[:space:]'
}

# pr_masters <overlay-root> -> the masters = value of layout.conf (may be empty)
pr_masters() {
    sed -nE 's/^[[:space:]]*masters[[:space:]]*=[[:space:]]*//p' "$1/metadata/layout.conf" | head -1
}

# pr_registered_location <repo-name> -> its location in the system config
pr_registered_location() {
    portageq repos_config / 2>/dev/null | awk -v r="[$1]" '
        /^\[/ { s = ($0 == r) }
        s && /^location[[:space:]]*=/ { sub(/^location[[:space:]]*=[[:space:]]*/, ""); print; exit }'
}

# pr_repos_conf <overlay-root> -> a COMPLETE repos.conf on stdout: the system
# config (masters included — egencache deletes cache entries and still exits 0
# when a master is missing) with this repo's location set to the checkout, or
# a section appended when the repo is not registered at all.
pr_repos_conf() {
    local root="$1" name conf
    name=$(pr_repo_name "$root")
    conf=$(portageq repos_config / 2>/dev/null) || conf=""
    [[ -n "$conf" ]] || pr_die "portageq repos_config / returned nothing; is Portage installed?"
    if grep -qxF "[$name]" <<<"$conf"; then
        awk -v r="[$name]" -v loc="$root" '
            /^\[/ { s = ($0 == r) }
            s && /^location[[:space:]]*=/ { print "location = " loc; next }
            { print }' <<<"$conf"
    else
        printf '%s\n\n[%s]\nlocation = %s\nmasters = %s\n' \
            "$conf" "$name" "$root" "$(pr_masters "$root")"
    fi
}

# pr_make_root <workdir> <overlay-root> [path-dir...]
# Builds <workdir>/root as described at the top and prints its path. Extra
# arguments are directories prepended to PATH inside the ebuild environment.
# Reads PR_DISTDIR (default: the system DISTDIR when writable, else
# <workdir>/distfiles) and PR_EXTRA_MAKECONF (appended verbatim).
pr_make_root() {
    local work="$1" root="$2" cr etc f base reg prof
    shift 2
    cr="$work/root"
    etc="$cr/etc/portage"
    mkdir -p "$etc" "$work/tmp" "$work/packages"
    for f in "$BENTOO_DEV_ETC_PORTAGE"/*; do
        [[ -e "$f" || -L "$f" ]] || continue
        base=${f##*/}
        case "$base" in
            make.conf|repos.conf|make.profile|bashrc) continue ;;
        esac
        ln -s -- "$f" "$etc/$base"
    done

    prof=$(readlink -f -- "$BENTOO_DEV_ETC_PORTAGE/make.profile" 2>/dev/null || true)
    reg=$(pr_registered_location "$(pr_repo_name "$root")")
    if [[ -n "$prof" && -n "$reg" && "$prof" == "$reg"/* && -d "$root${prof#"$reg"}" ]]; then
        prof="$root${prof#"$reg"}"
    fi
    [[ -n "$prof" ]] && ln -s -- "$prof" "$etc/make.profile"

    pr_repos_conf "$root" > "$etc/repos.conf"

    local distdir="${PR_DISTDIR:-}"
    if [[ -z "$distdir" ]]; then
        distdir=$(portageq envvar DISTDIR 2>/dev/null || true)
        [[ -n "$distdir" && -w "$distdir" ]] || distdir="$work/distfiles"
    fi
    mkdir -p "$distdir"

    {
        [[ -r "$BENTOO_DEV_ETC_PORTAGE/make.conf" ]] && echo "source $BENTOO_DEV_ETC_PORTAGE/make.conf"
        echo "# bentoo-dev private config root: unprivileged, nothing is merged."
        echo "PORTAGE_TMPDIR=\"$work/tmp\""
        echo "PKGDIR=\"$work/packages\""
        echo "DISTDIR=\"$distdir\""
        # shellcheck disable=SC2016  # expanded by Portage, not here
        echo 'FEATURES="${FEATURES} -userpriv -usersandbox -userfetch -usersync unprivileged"'
        echo "PORTAGE_USERNAME=\"$(id -un)\""
        echo "PORTAGE_GRPNAME=\"$(id -gn)\""
        echo "PORTAGE_INST_UID=\"$(id -u)\""
        echo "PORTAGE_INST_GID=\"$(id -g)\""
        [[ -n "${PR_EXTRA_MAKECONF:-}" ]] && printf '%s\n' "$PR_EXTRA_MAKECONF"
    } > "$etc/make.conf"

    {
        [[ -r "$BENTOO_DEV_ETC_PORTAGE/bashrc" ]] && echo "source $BENTOO_DEV_ETC_PORTAGE/bashrc"
        local d
        for d in "$@"; do
            # Sourced once per phase: guard against prepending it again.
            # shellcheck disable=SC2016  # expanded in the ebuild environment
            printf 'case ":${PATH}:" in *":%s:"*) ;; *) PATH="%s:${PATH}" ;; esac\n' "$d" "$d"
        done
    } > "$etc/bashrc"

    [[ ! -L "$etc/make.conf" ]] || pr_die "refusing: $etc/make.conf is a symlink"
    printf '%s\n' "$cr"
}
