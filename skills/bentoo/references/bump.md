# Reference: bump

Procedure for the `bump` intent (version update of an existing ebuild) of the
`bentoo` skill. It runs **inline, in the main thread** — see "Why inline" in
`SKILL.md`.

## Required arguments

- `<category/package>` (already present in the overlay)
- `<new-version>`
- Snapshot bumps: `<commit-hash>` + the `YYYYMMDD` date (ask if not supplied)

If the package does not exist, confirm with the user whether this is a
`create` rather than a `bump`.

## Bump mode

- **Standard**: `<pkg>-<old>` → `<pkg>-<new>`
- **Snapshot**: `<pkg>-<base>_p<YYYYMMDD>` — updates `GIT_COMMIT` (or the
  equivalent) and the date
- **Live** (`9999.ebuild`): usually needs no bump; tell the user

## Step 1 — Identify the latest ebuild

List the package directory, take the highest version (or most recent
`_p<YYYYMMDD>`), and read it in full.

## Step 2 — Copy to the new version

`cp <old>.ebuild <new>.ebuild` — exact new version string; snapshots are
`<package>-<version>_p<YYYYMMDD>.ebuild`.

## Step 3 — Edit only what the new version needs

Do not refactor unrelated code.

- **Snapshot**: `GIT_COMMIT` / `EGIT_COMMIT`; the date in SRC_URI if the
  distfile name encodes it; `S=` if it references the old commit or date.
- **Standard**: hardcoded version-derived variables (`MY_P`, `MY_PV`); SRC_URI
  parts not derived from `${PV}`; `S=` if it is not derived from `${P}`.
- **Always**: SRC_URI fetches the new distfile; `S=` matches what the new
  tarball extracts to (the most common bump failure); every pinned hash
  variable is updated; a `->` rename has both URL and target updated.
- Keep the previous KEYWORDS; add arches only when asked.

## Step 3b — Bundled dependencies (Rust / Go)

A Rust or Go bump is not finished when PV changed: `CRATES` / `GIT_CRATES` must
match the **new** `Cargo.lock`, and a Go vendor/deps tarball must match the new
`go.sum`. Copying the previous list compiles nothing offline — and a lock that
did not change between versions does not prove the old list was ever right.

```
${CLAUDE_PLUGIN_ROOT}/scripts/refresh-crates.sh <new-ebuild>          # check
${CLAUDE_PLUGIN_ROOT}/scripts/refresh-crates.sh --apply <new-ebuild>  # Rust: rewrite CRATES
```

It downloads only the main tarball, unpacks it, compares, and with `--apply`
runs `pycargoebuild -i <ebuild> <extracted-dir>` (in place: CRATES, GIT_CRATES,
crate LICENSE+= only — run it **before** editing other variables of a snapshot
bump). Exit 3 = still stale; for Go it says when a new vendor/deps tarball must
be built and published.

**Pinned partners.** If this package and another are pinned to each other by
`${PV}` (`~cat/b-${PV}`, `=cat/b-${PV}*` in either direction — a library and
its bindings, a `-bin` and its data, mesa and mesa_clc), bump them together in
the same change. `quick-lint.sh` warns when the partner at that version is
missing from the overlay.

## Step 4 — Remove old versions (only if asked)

Confirm the new ebuild exists and is valid first. Never remove the only ebuild
in a directory (the `safety-rm-check` hook asks before that happens).

## Step 5 — Manifest

`cd <overlay-root> && pkgdev manifest <category>/<package>` — always with the
explicit target (a bare `pkgdev manifest` at the root rewrites every Manifest);
`ebuild <path-to-new-ebuild> manifest` when pkgdev is missing. Must exit 0; a
fetch failure means SRC_URI or network. Under thin-manifests the old DIST entry is replaced
automatically; do not edit the Manifest by hand.

A fetch failure, or a hash that differs from what upstream should serve:
`${CLAUDE_PLUGIN_ROOT}/scripts/verify-distfile.sh <new-ebuild>` downloads every
URI with GET (never HEAD), compares size + BLAKE2B + SHA512 with the Manifest,
names 404s and geo-redirects, and suggests fallback URIs.

## Step 6 — md5-cache (only if the overlay ships `metadata/md5-cache/`)

The bump orphaned the previous version's entry; Portage never cleans it up.

```
${CLAUDE_PLUGIN_ROOT}/scripts/egencache-checkout.sh --revert <overlay-checkout> <category>/<package>
```

It writes a complete repos.conf whose `location` for this repo is the checkout
(the registered location is usually the synced copy; `PORTAGE_CONFIGROOT` and
`PORTAGE_REPOSITORIES` are ignored by egencache), runs egencache with a private
`--config-root` (the host profile may live in the synced copy), treats an
error printed with exit 0 as a failure, and lists every md5-cache /
`use.local.desc` change outside `<category>/<package>`; `--revert` restores
those (only files this run changed). Exit 3 without `--revert` means
out-of-scope changes are waiting for you.

Skip this step, and say so, when `metadata/md5-cache/` is absent.

## Step 6b — Prove it builds (when asked, or for a risky bump)

```
${CLAUDE_PLUGIN_ROOT}/scripts/pretend-resolve.sh --overlay <overlay-checkout> =<category>/<package>-<new>
${CLAUDE_PLUGIN_ROOT}/scripts/prove-build.sh <new-ebuild> --until=install
```

Both run without root against the checkout. `prove-build.sh` ends with
`VERDICT: PASS — STOPPED AT <phase> — not merged`: report that line as is. A
`--until=compile` PASS says nothing about `src_install`.

## Step 7 — Report

`old → new`; files created / removed (absolute paths); Manifest regenerated;
md5-cache refreshed / not applicable; any non-obvious change (`S=`,
`GIT_COMMIT`, `MY_P`, `MY_PV`). Suggest the `qa` intent next.

## Several packages

Do them one after another in this thread — each bump reuses what the previous
one taught you about the overlay. Fan out only the read-only part (finding each
upstream's latest version / commit) to parallel sub-agents when it is slow.
