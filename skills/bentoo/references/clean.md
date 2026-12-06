# Reference: clean

Procedure for the `clean` intent (overlay maintenance) of the `bentoo` skill.
It runs **inline, in the main thread** — see "Why inline" in `SKILL.md`. The
scan half is read-only and may be fanned out to parallel sub-agents on a large
overlay; every change is applied here.

## Modes

- `clean`: remove obsolete versions (keeps live ebuilds and the newest version;
  never empties a directory).
- `refresh-manifests`: regenerate stale Manifests. With `pkgdev manifest`,
  **always pass an explicit target** — with no target it rewrites the whole overlay.
- `refresh-cache`: regenerate `metadata/md5-cache` per package (only when the
  overlay keeps that directory) and drop orphan entries left by earlier bumps.
- `full-audit`: detect problems (obsolete versions, stale Manifests, missing
  metadata.xml, orphan DIST entries) and fix them.
- `news`: create or edit a GLEP 42 news item under
  `metadata/news/YYYY-MM-DD-slug/` from
  `${CLAUDE_PLUGIN_ROOT}/assets/templates/news-item.txt`
  (`Title/Author/Posted/Revision/News-Item-Format` plus `Display-If-*`).
- `updates`: record moves in `profiles/updates/<Qn-YYYY>`
  (`move <old> <new>`, `slotmove <atom> <old> <new>`).
- `mask`: add or edit `profiles/package.mask` entries following the GLEP 84
  format (an author/date line plus the reason, in a comment block directly
  above the atom(s), is mandatory).

For `mask` and `full-audit`, load `package.mask` verbatim with
`bash ${CLAUDE_PLUGIN_ROOT}/scripts/overlay-context.sh --full`. It is **not**
in the skill's default context — ~15 KB the other modes never use.

## Required arguments

- `<scope>`: one `<category/package>` or `--all`
- The mode (if ambiguous, ask: "prune old versions, regenerate manifests, or a
  full audit?")

When the scope is `--all` and the mode removes files, ask the user for explicit
confirmation first — a destructive action at scale.

## Step 1 — Scan (read-only)

For each `category/package/`: multiple versions that may need pruning; DIST
lines no ebuild references; missing or stale Manifest; missing metadata.xml.
Build the full list before changing anything.

## Step 2 — Act

**Removing obsolete ebuilds**
- Confirm the newest ebuild exists and is non-empty first.
- Never leave a package directory with zero ebuilds; never remove a 9999
  unless explicitly asked.

**Regenerating Manifests**
- `cd <overlay-root> && pkgdev manifest <cat>/<pkg>` per package (never bare),
  or `ebuild <newest-ebuild> manifest` when pkgdev is missing.
- This refreshes DIST lines for distfiles still referenced; it does not
  necessarily drop lines whose ebuild still exists. Verify before deleting any
  DIST line by hand.
- A failure (e.g. network) is logged and the batch continues; report all
  failures at the end.

**md5-cache** (only when `metadata/md5-cache/` exists)
- Every bump leaves the previous entry behind; count orphans by comparing
  entries against live ebuilds.
- Regenerate per package with
  `${CLAUDE_PLUGIN_ROOT}/scripts/egencache-checkout.sh --revert <overlay> <cat/pkg>...`
  (see `bump.md` Step 6: checkout-aware repos.conf, explicit targets, and the
  out-of-scope rewrites reported and reverted).
- Never run `pkgcheck scan` in a checkout another session is using: it rewrites
  md5-cache in the tree it scans.

**Missing metadata.xml**
- Minimal valid file: XML declaration, `<pkgmetadata>`, `<maintainer>` from
  `CLAUDE_PLUGIN_OPTION_MAINTAINER_*` (or the overlay profile).

## Step 3 — Report

Packages scanned / removed / Manifest regenerated / metadata created; orphan
md5-cache entries before and after (or "the overlay keeps no md5-cache");
failures; final overlay state.
