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

## Step 4 — Remove old versions (only if asked)

Confirm the new ebuild exists and is valid first. Never remove the only ebuild
in a directory (the `safety-rm-check` hook asks before that happens).

## Step 5 — Manifest

`cd <overlay-root> && pkgdev manifest <category>/<package>` — always with the
explicit target (a bare `pkgdev manifest` at the root rewrites every Manifest);
`ebuild <path-to-new-ebuild> manifest` when pkgdev is missing. Must exit 0; a
fetch failure means SRC_URI or network. Under thin-manifests the old DIST entry is replaced
automatically; do not edit the Manifest by hand.

## Step 6 — md5-cache (only if the overlay ships `metadata/md5-cache/`)

The bump orphaned the previous version's entry; Portage never cleans it up.

```
conf=$(portageq repos_config / | awk -v loc="<overlay-checkout>" \
    '/^\[/{s=($0=="[<repo-name>]")} s&&/^location[[:space:]]*=/{print "location = " loc; next} {print}')
egencache --repositories-configuration "$conf" --update --repo <repo-name> <category>/<package>
git -C <overlay-checkout> status --porcelain -- metadata/
```

Three traps, all load-bearing:
- `portageq repos_config /` alone names the **registered** location (e.g.
  `/var/db/repos/<repo>`), not the checkout you are editing — hence the `awk`
  that rewrites `location` for this repo only. `PORTAGE_CONFIGROOT` and
  `PORTAGE_REPOSITORIES` are ignored by `egencache`.
- Always pass the explicit `<category>/<package>`; without it egencache walks
  the whole overlay.
- egencache can still rewrite files outside the target (other md5-cache
  entries, `profiles/use.local.desc`). Restore anything outside
  `<category>/<package>` that `git status` shows.

Skip this step, and say so, when `metadata/md5-cache/` is absent.

## Step 7 — Report

`old → new`; files created / removed (absolute paths); Manifest regenerated;
md5-cache refreshed / not applicable; any non-obvious change (`S=`,
`GIT_COMMIT`, `MY_P`, `MY_PV`). Suggest the `qa` intent next.

## Several packages

Do them one after another in this thread — each bump reuses what the previous
one taught you about the overlay. Fan out only the read-only part (finding each
upstream's latest version / commit) to parallel sub-agents when it is slow.
