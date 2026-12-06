#!/usr/bin/env bats
# scripts/egencache-checkout.sh against a stub egencache/portageq.

load helpers

setup() {
    command -v git >/dev/null || skip "git not installed"
    OV="$BATS_TEST_TMPDIR/checkout"
    mk_overlay "$OV" testov
    stub_bin
    fake_etc_portage
    stub_portageq testov /var/db/repos/testov
    # No commit (and so no identity) needed: staged files are what
    # `git status` and `git checkout --` compare against.
    git -C "$OV" init -q
    git -C "$OV" add -A
    # The stub behaves like the real egencache: it regenerates the requested
    # package AND rewrites an unrelated entry. It records its arguments.
    stub egencache \
        "printf '%s\n' \"\$@\" > '$BATS_TEST_TMPDIR/egencache.args'" \
        "[[ -n \"\${EGENCACHE_FAIL:-}\" ]] && { echo \"!!! Unavailable repository 'gentoo' referenced by masters entry\"; exit 0; }" \
        "echo regen > '$OV/metadata/md5-cache/dev-util/foo-1.0'" \
        "echo reordered > '$OV/metadata/md5-cache/dev-util/other-1.0'" \
        "echo new > '$OV/metadata/md5-cache/dev-util/stray-2.0'"
}

@test "--help documents the usage" {
    run "$SCRIPTS/egencache-checkout.sh" --help
    [ "$status" -eq 0 ]
    [[ "$output" == *"<overlay-path> <cat/pkg>"* ]]
}

@test "the repos.conf points the repo at the checkout and keeps the master" {
    run "$SCRIPTS/egencache-checkout.sh" --dry-run "$OV" dev-util/foo
    [ "$status" -eq 0 ]
    [[ "$output" == *"location = $OV"* ]]
    [[ "$output" != *"location = /var/db/repos/testov"* ]]
    [[ "$output" == *"[gentoo]"* ]]
}

@test "regenerates only the given package and passes --config-root" {
    run "$SCRIPTS/egencache-checkout.sh" "$OV" dev-util/foo
    grep -qx -- '--config-root' "$BATS_TEST_TMPDIR/egencache.args"
    grep -qx -- 'dev-util/foo' "$BATS_TEST_TMPDIR/egencache.args"
    run grep -cx 'dev-util/other' "$BATS_TEST_TMPDIR/egencache.args"
    [ "$output" = 0 ]
}

@test "reports out-of-scope rewrites and exits 3 without --revert" {
    run "$SCRIPTS/egencache-checkout.sh" "$OV" dev-util/foo
    [ "$status" -eq 3 ]
    [[ "$output" == *"1 change(s) in scope"* ]]
    [[ "$output" == *"metadata/md5-cache/dev-util/foo-1.0"* ]]
    [[ "$output" == *"2 change(s) OUTSIDE scope"* ]]
    [[ "$output" == *"dev-util/other-1.0"* && "$output" == *"dev-util/stray-2.0"* ]]
    [ "$(cat "$OV/metadata/md5-cache/dev-util/other-1.0")" = reordered ]
}

@test "--revert restores out-of-scope files and keeps the in-scope one" {
    run "$SCRIPTS/egencache-checkout.sh" --revert "$OV" dev-util/foo
    [ "$status" -eq 0 ]
    [[ "$output" == *"reverted 2 out-of-scope change(s)"* ]]
    [ "$(cat "$OV/metadata/md5-cache/dev-util/other-1.0")" = cached ]
    [ ! -e "$OV/metadata/md5-cache/dev-util/stray-2.0" ]
    [ "$(cat "$OV/metadata/md5-cache/dev-util/foo-1.0")" = regen ]
}

@test "--revert never touches a file that was already dirty before the run" {
    echo "my own edit" > "$OV/metadata/md5-cache/dev-util/other-1.0"
    run "$SCRIPTS/egencache-checkout.sh" --revert "$OV" dev-util/foo
    # The stub overwrote it, but it was dirty before: not ours to revert.
    [ "$(cat "$OV/metadata/md5-cache/dev-util/other-1.0")" = reordered ]
    [[ "$output" == *"reverted 1 out-of-scope change(s)"* ]]
}

@test "an egencache error printed with exit 0 is still a failure" {
    EGENCACHE_FAIL=1 run "$SCRIPTS/egencache-checkout.sh" "$OV" dev-util/foo
    [ "$status" -eq 1 ]
    [[ "$output" == *"egencache failed"* ]]
}

@test "a package name that is only a prefix is not in scope" {
    echo regen > "$OV/metadata/md5-cache/dev-util/foo-bar-1.0"
    stub egencache "echo regen2 > '$OV/metadata/md5-cache/dev-util/foo-bar-1.0'; echo x > '$OV/metadata/md5-cache/dev-util/foo-1.0'"
    git -C "$OV" add -A
    run "$SCRIPTS/egencache-checkout.sh" "$OV" dev-util/foo
    [ "$status" -eq 3 ]
    [[ "$output" == *"OUTSIDE scope"*"foo-bar-1.0"* ]]
}

@test "rejects a path that is not an overlay" {
    run "$SCRIPTS/egencache-checkout.sh" "$BATS_TEST_TMPDIR" dev-util/foo
    [ "$status" -eq 1 ]
    [[ "$output" == *"not an overlay"* ]]
}
