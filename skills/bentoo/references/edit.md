# Reference: edit

Procedure for the `edit` intent (surgical change to an existing ebuild, same
version) of the `bentoo` skill. It runs **inline, in the main thread** — see
"Why inline" in `SKILL.md`.

## Required arguments

- `<target ebuild>` (a path or `<category/package>`)
- A clear description of the change

If the change involves a patch file, confirm its path and content first.

## Step 1 — Read and understand

Read the ebuild in full: EAPI, inherited eclasses (each changes which
functions and variables exist), every variable, every phase function.

## Step 2 — Impact analysis, before touching anything

- USE flag added/removed → IUSE, conditional deps, metadata.xml
- Dependency added/removed → DEPEND (target, build-time) vs RDEPEND (runtime)
  vs BDEPEND (build host); slot operator when the dep needs one
- Patch → file under `files/`, referenced in PATCHES or `eapply`
- SRC_URI / distfile change → Manifest must be regenerated
- Eclass change → phase calls and variables may change with it

## Step 3 — Apply

Keep the file's indentation, tab/space use, quoting and comment style. Do not
reformat what you are not changing.

## Step 4 — Verify consistency

- New USE flag: in IUSE, conditional dep block if needed, `<flag>` in metadata.xml
- New dependency: correct class and slot operator
- New patch: file exists under `files/`, referenced correctly
- SRC_URI change: regenerate the Manifest (`cd <overlay-root> && pkgdev manifest
  <category>/<package>`, explicit target, exit 0). A change that touches neither
  SRC_URI nor a variable it expands needs no Manifest run under thin-manifests.

To prove a build fix: `${CLAUDE_PLUGIN_ROOT}/scripts/prove-build.sh <ebuild>
--until=<phase that failed>` (use `--path DIR` when the fix needs a different
tool on PATH — a PATH set on the command line never reaches the ebuild).

## Step 5 — Report

Every file modified (absolute paths), a summarised diff with the reason, and
the consistency checklist above confirmed. Suggest the `qa` intent next.

## References to load only when the situation applies

- Choosing or switching an eclass → `${CLAUDE_PLUGIN_ROOT}/references/eclass-guide.md`
- Go, Rust, Java, Python, Ruby, Perl, Electron → `${CLAUDE_PLUGIN_ROOT}/references/language-ecosystems.md`
- USE-conditional / REQUIRED_USE / slot deps → `${CLAUDE_PLUGIN_ROOT}/references/dependency-syntax.md`
