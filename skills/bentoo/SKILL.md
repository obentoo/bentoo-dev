---
name: bentoo
description: >
  Full maintenance of Gentoo ebuilds and overlays behind a single entry point.
  Takes a natural-language instruction, routes it to the right operation
  (create / bump / edit / QA / clean overlay / Python compat), and asks when it
  is ambiguous.
when_to_use: >
  Use for ANY operation on Gentoo ebuilds or overlays. Triggers:
  "create ebuild", "new package", "package from source/deb/AppImage/git",
  "bump version", "update package", "bump mesa to 26.0.5", "snapshot bump",
  "new version", "update ebuild", "edit ebuild", "add USE flag",
  "fix dependencies", "add patch", "modify src_install",
  "fix build with gcc-15", "check QA", "validate ebuild", "lint ebuild",
  "pkgcheck", "audit ebuild", "clean overlay", "prune old versions",
  "remove old versions", "regenerate manifests", "refresh manifests",
  "fix overlay health", "create news item", "record pkgmove", "package move",
  "mask a package", "new overlay", "bootstrap overlay", "init repository",
  "add python 3.15", "add python3_15 to PYTHON_COMPAT", "new python target",
  "python compat sweep".
allowed-tools: Read, Write, Edit, Bash, Glob, Grep, Agent
argument-hint: "<natural-language instruction>"
paths:
  - "**/*.ebuild"
  - "**/metadata.xml"
  - "**/Manifest"
  - "**/files/**"
  - "**/profiles/**"
  - "**/eclass/**"
  - "**/metadata/layout.conf"
---

# bentoo

Single entry point for Gentoo ebuild and overlay work. Takes a natural-language
instruction through `$ARGUMENTS`, classifies the intent, asks the user when it is
ambiguous, loads the procedure for that intent, and carries it out **in this
thread**. Sub-agents are used only for read-only work.

## Overlay context (preprocessed)

!`bash ${CLAUDE_PLUGIN_ROOT}/scripts/overlay-context.sh 2>/dev/null || echo "No overlay detected"`

Pick the profile from the **actual conventions of the detected overlay** — the
output above: `masters`, `thin-manifests`, `manifest-hashes`, custom eclasses —
not from its name:

- If `${CLAUDE_PLUGIN_ROOT}/assets/profiles/<detected-name>.md` exists, use it as
  the worked example for that overlay (e.g. `bentoo.md`).
- Otherwise use `${CLAUDE_PLUGIN_ROOT}/assets/profiles/default.md`, which is
  self-contained and follows official Gentoo policy only.

Whatever the overlay's own `layout.conf` / `profiles/` declares always wins over
a convention assumed by an example profile.

The block above is the **bounded summary** (~1.3 KB), served from the session
cache written by `cache-overlay.sh`. The verbatim dump of `layout.conf` +
`profiles/package.mask` (~17 KB on a real overlay) is **not** included: load it
on demand, and only for the `clean` / `mask` intents, with

```
bash ${CLAUDE_PLUGIN_ROOT}/scripts/overlay-context.sh --full
```

If the summary lists **"Overlay verification scripts"**, those belong to the
overlay and catch failures `pkgcheck` lets through — the `qa` intent must run them.

## User input

```
$ARGUMENTS
```

## Step 1 — Classify the intent

Read `$ARGUMENTS` together with the conversation context and settle on ONE of the
seven intents below. **If the input is empty**, ask the user what they want to do
and list the seven options.

| Intent | When it applies | Runs | Reference |
|--------|-----------------|------|-----------|
| `create` | A brand-new package that does not exist in the overlay yet. E.g. "create an ebuild for X", "new package", "package XYZ from source/deb/AppImage/git" | inline | `references/create.md` |
| `bump`   | Raise the version of an existing ebuild (copy the previous version, update version/commit/SRC_URI). E.g. "bump mesa to 26.0.5", "snapshot bump", "update to the new version" | inline | `references/bump.md` |
| `edit`   | A surgical change to an ebuild that already exists, keeping the same version. E.g. "add USE flag", "fix dependencies", "add patch", "fix build with gcc-15", "modify src_install" | inline | `references/edit.md` |
| `qa`     | Read-only validation of ebuilds. E.g. "validate QA", "lint", "pkgcheck", "audit ebuild" | inline, or `qa-checker` for a wide audit | `references/qa.md` |
| `clean`  | Overlay-wide maintenance: prune old versions, regenerate Manifests in batch, create missing metadata.xml, news items (GLEP 42), `profiles/updates`, `package.mask`. E.g. "clean the overlay", "remove old versions", "fix overlay health", "create news", "record pkgmove" | inline | `references/clean.md` |
| `bootstrap` | Create a new overlay from scratch (`profiles/repo_name`, `profiles/categories`, `metadata/layout.conf`). E.g. "new overlay", "bootstrap overlay", "init repository" | inline | `references/bootstrap.md` |
| `compat` | Add a new implementation target (e.g. `python3_15`) to `PYTHON_COMPAT` across a set of packages, checking each dependency supports it first. E.g. "add python 3.15 to the overlay", "python3_15 for dev-python/*" | inline; read-only checks may fan out | `references/compat.md` |

### Disambiguation rules

When two intents could apply, **ask the user before proceeding**. The common cases:

- **"update foo"** → could be `bump` (raise the version) OR `edit` (fix a build at
  the same version). Ask: *"Update to a new version (bump), or apply a fix while
  keeping the current version (edit)?"*
- **"create a new version"** → could be `create` (a package that does not exist)
  OR `bump` (the next version of an existing one). Check whether the package is
  already in the overlay; if it is, this is `bump`. Ask if it is still ambiguous
  after that check.
- **"fix overlay"** → could be `clean` (batch maintenance) OR `qa` (read-only
  audit). Ask whether the user wants a report only (`qa`) or fixes applied (`clean`).
- **"add python 3.15 to foo"** → one package and nothing else → `edit` is fine;
  several packages, a category or the whole overlay → `compat`, which checks
  dependencies before editing.
- **Empty or generic input** ("help with an ebuild", "work on the overlay") → ask
  which of the seven operations they mean.

Never invent a missing argument: when the intent is clear but a parameter is
absent (`<category/package>`, `<version>`, a description of the change), ask for
it explicitly.

## Step 2 — Load the reference

Once the intent is classified (and disambiguated if needed), read the matching
file with the `Read` tool:

- `${CLAUDE_PLUGIN_ROOT}/skills/bentoo/references/create.md`
- `${CLAUDE_PLUGIN_ROOT}/skills/bentoo/references/bump.md`
- `${CLAUDE_PLUGIN_ROOT}/skills/bentoo/references/edit.md`
- `${CLAUDE_PLUGIN_ROOT}/skills/bentoo/references/qa.md`
- `${CLAUDE_PLUGIN_ROOT}/skills/bentoo/references/clean.md`
- `${CLAUDE_PLUGIN_ROOT}/skills/bentoo/references/bootstrap.md`
- `${CLAUDE_PLUGIN_ROOT}/skills/bentoo/references/compat.md`

The reference carries the procedure, the required arguments, and the checks
specific to that intent. For `create`, `bump`, `edit` and `compat`, also read
`${CLAUDE_PLUGIN_ROOT}/references/gotchas.md` once per session — the critical
Gentoo gotchas every ebuild write must respect.

## Step 3 — Execute inline

Follow the reference's steps in this thread, with the profile above as the
overlay's conventions. Do **not** hand a write task to a sub-agent.

### Why inline

A sub-agent starts from an empty context. For a write it must first re-learn
everything this thread already holds — the overlay, the upstream, the failing
log line, what the user said — before it can change a single file. Measured on
real use, that made delegated writes cost more tokens and more wall-clock time
than doing them here, and raising `effort` above the session default bought
nothing. On bentoo, writer sub-agents also stopped at their turn limits and
handed back partial work (creator 76 %, bumper 37 % of runs).

Sub-agents remain the right tool for **reading and exploration**, where a clean
context is an advantage rather than a cost: a wide QA audit (`qa-checker`), or
fanning out independent read-only lookups in parallel — the latest upstream
version of N packages, a license survey, a parity sweep. Give each one only
the question, get back only the answer, and apply the result here.

## Step 4 — Post-execution

Run the checks listed in that intent's reference and present the result:
absolute paths, diff, counts, and PASS/FAIL where applicable. The Stop hook
blocks the end of the turn while an ebuild you wrote still lacks its Manifest
entry, or a package directory you wrote lacks `metadata.xml` / `Manifest`.

## Notes

- This skill **runs inline** (do not use `context: fork`) so it can ask the user
  for clarification when the intent is ambiguous.
- The only plugin sub-agent is `qa-checker` (read-only; `agents/qa-checker.md`),
  which preloads the gotchas through the internal `gotchas` skill.
- Canonical Gentoo docs (PMS, devmanual, wiki, GLEPs) are indexed in
  `${CLAUDE_PLUGIN_ROOT}/references/external-docs.md` — consult it on demand when
  the embedded knowledge is not enough.
