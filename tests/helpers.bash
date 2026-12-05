# Shared fixtures for the script tests (tests/scripts-*.bats). Loaded with
# `load helpers`. Everything lives under $BATS_TEST_TMPDIR; commands that would
# touch the system (portageq, egencache, emerge, ebuild, curl, pycargoebuild)
# are replaced by stubs on PATH.

SCRIPTS="$BATS_TEST_DIRNAME/../scripts"

# mk_overlay <dir> [repo-name] -> a minimal overlay with dev-util/foo-1.0
mk_overlay() {
    local ov="$1" name="${2:-testov}"
    mkdir -p "$ov/metadata/md5-cache/dev-util" "$ov/profiles" "$ov/dev-util/foo" "$ov/dev-util/other"
    printf 'masters = gentoo\nthin-manifests = true\n' > "$ov/metadata/layout.conf"
    echo "$name" > "$ov/profiles/repo_name"
    printf '# Copyright 2026\nEAPI=8\nSRC_URI="https://example.org/${P}.tar.gz"\nSLOT="0"\nLICENSE="MIT"\n' \
        > "$ov/dev-util/foo/foo-1.0.ebuild"
    cp "$ov/dev-util/foo/foo-1.0.ebuild" "$ov/dev-util/other/other-1.0.ebuild"
    echo cached > "$ov/metadata/md5-cache/dev-util/foo-1.0"
    echo cached > "$ov/metadata/md5-cache/dev-util/other-1.0"
}

# stub_bin -> a stub directory first on PATH
stub_bin() {
    STUB="$BATS_TEST_TMPDIR/stub"
    mkdir -p "$STUB"
    export PATH="$STUB:$PATH"
}

# stub <name> <body...> -> writes an executable bash stub
stub() {
    local name="$1"; shift
    { echo '#!/usr/bin/env bash'; printf '%s\n' "$@"; } > "$STUB/$name"
    chmod +x "$STUB/$name"
}

# stub_portageq <registered-name> <registered-location>
# repos_config prints a two-repo config; envvar DISTDIR prints a private dir.
stub_portageq() {
    local name="$1" loc="$2"
    mkdir -p "$BATS_TEST_TMPDIR/sysdist"
    cat > "$BATS_TEST_TMPDIR/repos.conf" <<EOF
[DEFAULT]
main-repo = gentoo

[$name]
location = $loc
masters = gentoo

[gentoo]
location = /var/db/repos/gentoo
EOF
    stub portageq \
        "case \"\$1\" in" \
        "  repos_config) cat '$BATS_TEST_TMPDIR/repos.conf' ;;" \
        "  envvar) echo '$BATS_TEST_TMPDIR/sysdist' ;;" \
        "esac"
}

# fake_etc_portage -> a stand-in for /etc/portage
fake_etc_portage() {
    local e="$BATS_TEST_TMPDIR/etc-portage"
    mkdir -p "$e/package.use" "$e/profiles-repo/default"
    echo 'USE="foo"' > "$e/make.conf"
    echo '# system bashrc' > "$e/bashrc"
    echo 'dev-libs/a bar' > "$e/package.use/system"
    ln -s "$e/profiles-repo/default" "$e/make.profile"
    export BENTOO_DEV_ETC_PORTAGE="$e"
}
