# bentoo-dev

**English** · [Português (Brasil)](README.pt-BR.md) · [Español](README.es.md) · [Русский](README.ru.md) · [简体中文](README.zh-CN.md)

A Claude Code plugin for developing and maintaining **Gentoo ebuilds and overlays**. Provides specialised skills, sub-agents, hooks, monitors, and reference material for the full lifecycle of an ebuild — create, edit, bump, clean, QA-validate.

> **Status:** v0.5.0 — writes run inline, hooks rebuilt on 234 real sessions (far fewer false reminders, lint errors and rm prompts), five no-root helper scripts, a `compat` intent for new Python targets (see `CHANGELOG.md`).
> **Spec target:** Claude Code v2.1.259+ (works on later releases).

> **Overlay-agnostic.** Although maintained by the Bentoo project, this plugin
> targets **any** active Gentoo overlay. Conventions are derived from the
> detected overlay's `metadata/layout.conf` (`masters`, `thin-manifests`,
> `manifest-hashes`), not from its name. Examples that mention the bentoo
> overlay are illustrative only.

### Minimum Claude Code versions

| Feature used by the plugin                                  | Minimum version |
|-------------------------------------------------------------|:---------------:|
| `--bare` flag (incompatible with `/bentoo-dev:*` commands)  | v2.1.81         |
| `SessionStart` / `CwdChanged` hooks                         | v2.1.83         |
| `PreToolUse` `permissionDecision: "ask"` JSON shape         | v2.1.83         |
| `permissionDecision: "defer"` (headless `-p` only)          | v2.1.89         |
| `hookSpecificOutput.sessionTitle` (UserPromptSubmit)        | v2.1.94         |
| `monitors/monitors.json` background monitors                | v2.1.105        |
| `claude plugin tag` (release publishing)                    | v2.1.118        |
| Exec-form hooks (`"args": []`)                              | v2.1.139        |
| `displayName` manifest field                                | v2.1.143        |
| `additionalContext` from `Stop`/`SubagentStop`              | v2.1.163        |
| `if:` conditions scoped correctly to the matched command    | v2.1.259        |
| Spec target overall                                          | **v2.1.259+**   |

Every row above was checked against the
[upstream CHANGELOG](https://github.com/anthropics/claude-code/blob/main/CHANGELOG.md),
except two that have no changelog entry and are carried over unverified:
`displayName` (v2.1.143) and the introduction of
`permissionDecision: "ask"` (v2.1.83 — a later entry at v2.1.101 refers to it as
already existing, so the feature is real; only the introducing version is
unconfirmed). `statusMessage` has no changelog entry either and is therefore
listed with no version at all rather than a guessed one.

The overall target is the highest entry, not a lower one: the plugin uses every
feature listed. v2.1.259 in particular fixed *"hook `if` conditions like
`Bash(cat *)` firing on unrelated Bash commands"* — this plugin routes sixteen
hooks through `if: Bash(cp *)` / `(mv *)` / `(sed *)` / `(cat *)` / `(tee *)` /
`(perl *)` / `(git mv *)` / `(pycargoebuild *)`, so on earlier versions those
fire on unrelated commands. The scripts exit 0 when the command wrote no
`.ebuild`, so the behaviour is correct either way; only the wasted spawns differ.

---

## Features

- **Single natural-language entry point** — `/bentoo-dev:bentoo "<instruction>"`.
  The skill receives a free-form request, classifies the intent
  (`create` / `bump` / `edit` / `qa` / `clean` / `bootstrap` / `compat`), asks the user when ambiguous,
  loads the matching procedure (`skills/bentoo/references/<intent>.md`), and
  carries it out **in the main thread**. Examples:
  - `/bentoo-dev:bentoo "create dev-libs/foo 1.2.3 from <upstream>"`
  - `/bentoo-dev:bentoo "bump app-misc/bar to 2.1"`
  - `/bentoo-dev:bentoo "add USE flag wayland to games-util/baz"`
  - `/bentoo-dev:bentoo "run QA on the whole overlay"` → `qa-checker` sub-agent
  - `/bentoo-dev:bentoo "clean the whole overlay"`
  - `/bentoo-dev:bentoo "bootstrap a new overlay at ~/myoverlay"`
  - `/bentoo-dev:bentoo "add python3_15 to every dev-python package"` → `compat`

  Auto-trigger by description-matching still works — *"bump mesa to 26.0.5"*
  or *"package XYZ from .deb"* invokes the skill automatically without typing `/bentoo-dev:bentoo`.
- **Writes inline, sub-agents only for reading.** A writer sub-agent must first
  re-learn everything the main thread already knows; measured, that cost more
  tokens and more time than doing the write inline, and `effort` above the
  session default bought nothing. The one plugin sub-agent is `qa-checker`
  (read-only, preloads the gotchas via `skills:`); the skill also fans out
  independent read-only lookups to parallel sub-agents. No component sets `effort`.
- **Deterministic hooks** covering 11 lifecycle events — see the full table under [Hooks](#hooks). The load-bearing ones:
  - `SessionStart` / `CwdChanged` (overlay auto-detect, cached as a bounded summary).
  - `PreToolUse` Bash (rm safety: `ask` only when a package would be left with no ebuild).
  - `PostToolUse` Write|Edit (lint, Manifest reminder — an Edit counts only when it touches `SRC_URI` or a variable it expands).
  - `PostToolUse` Bash `if: cp|mv|sed|cat|tee|perl|git mv|pycargoebuild` (catches `.ebuild` writes via Bash that bypass Write|Edit; only what the command actually **wrote** counts — `sed -n`, `grep`, the source of a `cp` are reads; `FileChanged` is intentionally not used — it matches literal filenames, not globs).
  - `Stop` / `SubagentStop` (Manifest + `metadata.xml` gate over the ebuilds **this thread** wrote — never other sessions' worktrees or drafts).
  - `PreCompact` (re-injects the overlay identity so it survives compaction) and
    `StopFailure` (logs API-error terminations to `${CLAUDE_PLUGIN_DATA}/stop-failures.log`).
- **Helper scripts that need no root** — `prove-build.sh` (run phases up to `install` in a private config root; `VERDICT: PASS — STOPPED AT <phase> — not merged`), `pretend-resolve.sh` (`emerge -pv` against the checkout), `egencache-checkout.sh` (md5-cache for the given packages only, collateral rewrites reverted), `refresh-crates.sh` (CRATES / Go vendor tarball vs the new lockfile, `pycargoebuild` on `--apply`), `verify-distfile.sh` (GET + size + hashes for every `SRC_URI`, never HEAD). See [Helper scripts](#helper-scripts).
- **Background monitors** (v2.1.105) for portage ELOG and, opt-in, `pkgcheck` findings, scoped to the relevant skill invocations.
- **Output style** `qa-report` for deterministic, parseable QA reports.
- **Localized permission prompts** — the `ask` prompt of the rm-safety hook follows your locale (`LANGUAGE`, `LC_ALL`, `LC_MESSAGES`, `LANG`, as in gettext) in Spanish, Brazilian Portuguese, Russian and Simplified Chinese, falling back to English. Everything Claude reads — skills, agents, references, hook context, `deny` and `block` reasons — stays English on purpose: a translated prompt makes the model worse and helps no user. See `scripts/lib/i18n.sh`.
- **English trigger phrases** consolidated in the `bentoo` skill `description` and `when_to_use` for high auto-trigger fidelity across all seven operations. Since 0.3.0 the skill no longer auto-triggers on an instruction written in another language; call it explicitly with `/bentoo-dev:bentoo "…"`.
- **15 ebuild templates** in `assets/templates/` (incl. `source-pypi`, `virtual`, `acct-user`, `acct-group`) + `metadata.xml` + a GLEP 42 `news-item.txt`; canonical placeholder substitution via `render-template.sh --env` with parametrized `@@EAPI@@` (renders 8 by default; `EAPI=9` opt-in) and `@@KEYWORDS@@`.
- **Per-overlay profiles** in `assets/profiles/` — currently `bentoo` and `default`.
- **Modular references** in `references/` — `gotchas.md` preloaded as a skill; the others lazy-loaded on demand.

---

## Installation

### Local (development / personal use)

Clone the repo into a working location and load the plugin via `--plugin-dir`:

```bash
git clone <this-repo> ~/.claude/plugins/bentoo-dev
claude --plugin-dir ~/.claude/plugins/bentoo-dev
```

### Marketplace

Install from the marketplace this repository holds (one step on Claude Code 2.1.275+):

```bash
/plugin install bentoo-dev --marketplace obentoo/bentoo-dev
```

On older versions, add the marketplace first:

```bash
/plugin marketplace add obentoo/bentoo-dev
/plugin install bentoo-dev@bentoo-dev
```

### Configure user values

Set your Gentoo identity once via `userConfig` (Claude Code prompts during install) or by editing the plugin config:

| Key                       | Purpose                                              | Default                  |
|---------------------------|------------------------------------------------------|--------------------------|
| `maintainer_email`        | `<email>` in `metadata.xml`                          | _(empty)_                |
| `maintainer_name`         | `<name>` in `metadata.xml` (optional, GLEP 68)       | _(empty)_                |
| `maintainer_type`         | `type=` attribute (`person` / `project` / `nobody`)  | `person`                 |
| `default_keywords`        | KEYWORDS for new ebuilds                             | `~amd64`                 |
| `preferred_overlay_path`  | Optional default overlay path (auto-detected if empty) | _(unset)_              |
| `pkgcheck_watch`          | Run the background `pkgcheck-watch` monitor          | `false`                  |

The maintainer values ship **empty**. With no email, the `create` procedure
asks you (or uses the overlay profile), and `render-template.sh` writes
`<!-- maintainer-needed -->` instead of inventing a `<maintainer>` block.

These values are exposed to scripts and sub-agents as `CLAUDE_PLUGIN_OPTION_*` environment variables (the spec-current prefix per Claude Code v2.1.x `env-vars` reference).

---

## Layout

```
bentoo-dev/
├── .claude-plugin/plugin.json      # manifest (semver, userConfig)
├── README.md
├── CHANGELOG.md
├── LICENSE
├── skills/                         # 1 user-invocable + 1 internal preload
│   ├── bentoo/
│   │   ├── SKILL.md                # natural-language router
│   │   └── references/             # progressive-disclosure detail per intent
│   │       ├── create.md
│   │       ├── bump.md
│   │       ├── edit.md
│   │       ├── qa.md
│   │       ├── clean.md
│   │       ├── bootstrap.md
│   │       └── compat.md           # new Python target across many packages
│   └── gotchas/SKILL.md            # internal: preloaded by qa-checker
├── agents/                         # read-only sub-agents only
│   └── qa-checker.md
├── hooks/hooks.json                # SessionStart / CwdChanged / PreToolUse / PostToolUse / SubagentStop / Stop / PreCompact
├── monitors/monitors.json          # portage-elog + pkgcheck-watch (v2.1.105+)
├── output-styles/qa-report.md      # deterministic QA report format
├── scripts/                        # shell helpers used by hooks / agents / monitors
│   ├── detect-overlay.sh           # --summary (default) | --full
│   ├── overlay-context.sh          # cache-first context for the skill
│   ├── lib/hook-common.sh          # shared payload/target helpers
│   ├── lib/i18n.sh                 # message catalogs for user-facing hook text
│   ├── lib/portage-root.sh         # private PORTAGE_CONFIGROOT (no root)
│   ├── lib/fetchmap.py             # SRC_URI fetch map via Portage
│   ├── lib/cargo_pick.py           # Cargo.toml names / workspace member (tomllib)
│   ├── prove-build.sh              # phases up to install, nothing merged
│   ├── pretend-resolve.sh          # emerge -pv against the checkout
│   ├── egencache-checkout.sh       # md5-cache for given packages only
│   ├── refresh-crates.sh           # CRATES / Go vendor vs new lockfile
│   ├── verify-distfile.sh          # GET + hash every SRC_URI
│   ├── python-compat.sh            # PYTHON_COMPAT with brace ranges expanded
│   ├── cache-overlay.sh            # SessionStart / CwdChanged hook target
│   ├── quick-lint.sh
│   ├── manifest-reminder.sh
│   ├── manifest-stale-check.sh
│   ├── safety-rm-check.sh
│   ├── monitor-elog.sh
│   ├── monitor-pkgcheck.sh
│   ├── render-template.sh          # substitutes @@VAR@@ in templates
│   ├── gentoo-ebuild-lint          # wrappers (bin/ until 0.5.0):
│   ├── gentoo-overlay-detect       #   run as ${CLAUDE_PLUGIN_ROOT}/scripts/<name>
│   ├── gentoo-overlay-cache
│   └── plugin-data-dir.sh
├── tests/                          # bats: hooks, i18n, every helper script, evals
├── references/                     # progressive-disclosure docs
│   ├── gotchas.md                  # preloaded via skills/gotchas
│   ├── eclass-guide.md
│   ├── dependency-syntax.md
│   └── language-ecosystems.md
├── assets/
│   ├── profiles/  (bentoo.md, default.md)
│   └── templates/  (15 *.ebuild + metadata.xml + news-item.txt)
└── evals/  (evals.json, trigger-queries.json)
```

---

## Hooks

| Event              | Matcher / Filter                              | Script                                | Purpose                                                                                       |
|--------------------|-----------------------------------------------|---------------------------------------|-----------------------------------------------------------------------------------------------|
| SessionStart       | _(none)_                                      | `cache-overlay.sh`                    | Detect active overlay once and cache summary + fields as `${CLAUDE_PLUGIN_DATA}/overlay.json`.                 |
| SessionEnd         | _(none)_                                      | `cleanup-cache.sh`                    | Drop the per-session overlay cache so the next session re-detects from scratch.               |
| CwdChanged         | _(none)_                                      | `cache-overlay.sh`                    | Refresh cache when the user navigates between overlays.                                       |
| UserPromptSubmit   | _(none)_                                      | `session-title.sh`                    | Auto-rename the session via `hookSpecificOutput.sessionTitle` for `/bentoo-dev:*` invocations. |
| PreToolUse         | `Bash` + `if: Bash(rm *)`                     | `safety-rm-check.sh`                  | `ask` before `rm`/`git rm` leaves an overlay package with no ebuild (operands only; globs expanded; temp dirs and clean git checkouts pass). |
| PreToolUse         | `Bash` + `if: Bash(git rm *)`                 | `safety-rm-check.sh`                  | Same gate for `git rm` (split entry — pipe-OR is not documented for `if:`).                   |
| PostToolUse        | `Write` / `Edit` + `if: *(*.ebuild)`          | `quick-lint.sh` + `manifest-reminder.sh` | Lint EAPI, copyright header + year, `eapply_user` (eclass `*_src_prepare` accepted), KEYWORDS, SLOT/LICENSE (eclass-aware), pinned partners; remind only when a DIST entry is missing, with `cd <root> && pkgdev manifest <cat/pkg>`. |
| PostToolUseFailure | `Bash`                                        | `manifest-failure-diagnose.sh`        | Classify `ebuild … manifest` / `pkgdev manifest` failures (network/checksum/404/perm) and suggest next steps. |
| PostToolUse        | `Bash` + `if: cp\|mv\|sed\|cat\|tee\|perl\|git mv\|pycargoebuild` | `quick-lint.sh` + `manifest-reminder.sh` | Catch `.ebuild` writes made via Bash (`sed -i`, redirects, copy/move destinations) that bypass `Write\|Edit`. |
| SubagentStop       | _(any)_                                       | `manifest-stale-check.sh`             | Same gate as Stop, over the ebuilds that subagent wrote (no-op for read-only agents).         |
| Stop               | _(any)_                                       | `manifest-stale-check.sh`             | Block turn end while an ebuild this thread wrote has no DIST entry for its version, or its package lacks `metadata.xml`. |
| StopFailure        | _(any)_                                       | `stopfailure-log.sh`                  | Log API-error terminations (rate limit, billing, max tokens) to `stop-failures.log`.           |
| PreCompact         | _(any)_                                       | `precompact-reinject-overlay.sh`      | Re-inject the cached overlay identity so it survives conversation compaction.                  |

All scripts read the canonical hook JSON payload from stdin, emit
`hookSpecificOutput` JSON shapes (`permissionDecision` / `additionalContext` /
`sessionTitle` / `{decision: "block", reason}`) on stdout, and exit 0. A hook
whose stdout parses and validates decides the outcome regardless of exit code.

Every hook uses **exec form** (`"args": []`): Claude Code spawns the script
directly with no shell, so there is no quoting to get wrong on a plugin path
containing a space. `${CLAUDE_PLUGIN_ROOT}` is substituted in both forms, and
both export it on the spawned process. Each hook also declares a
`statusMessage`, so the spinner names what is running.

The `Stop` and `SubagentStop` hooks honour the `stop_hook_active` loop guard.
Claude Code overrides a `Stop` hook after **eight** consecutive blocks; raise
that with `CLAUDE_CODE_STOP_HOOK_BLOCK_CAP` if a convergence legitimately needs
more.

### Context budget: the overlay summary is bounded on purpose

`scripts/overlay-context.sh` is what the `bentoo` skill injects at load time. It
serves the **bounded summary** (~1.3 KB) out of the session cache written by
`cache-overlay.sh`, and only re-runs detection when the cache does not cover the
current directory.

The verbatim `metadata/layout.conf` + `profiles/package.mask` dump is **not** in
that summary. On a real overlay `package.mask` alone is ~15 KB — about 4k tokens
injected on every single invocation, for something only the `clean` / `mask`
intents ever read. Load it explicitly when you need it:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/overlay-context.sh" --full   # layout.conf + package.mask
bash "${CLAUDE_PLUGIN_ROOT}/scripts/detect-overlay.sh" --summary  # same summary, no cache
```

### Batch linting without the model

`scripts/quick-lint.sh` doubles as a CLI. The `qa-checker` agent calls it once
per run so the eight mechanical checks cost nothing:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/quick-lint.sh" --json <ebuild> [<ebuild> ...]
# -> {"results":[{"file","errors","warnings"}],"summary":{"files","errors","warnings","status"}}
```

Severity follows PMS: missing `SLOT` or `LICENSE` is an **error** (SLOT has no
implicit default in EAPI 8); a stale copyright year is a **warning**. `LICENSE`
is deliberately not required for `virtual/*`, `acct-user/*` and `acct-group/*`,
which install no files. SLOT / LICENSE set by an inherited eclass (followed
through its own `inherit`s, e.g. `kernel-build` → `kernel-install`), inside an
`if`, or after `&&` count as set; an eclass `*_src_prepare` call satisfies the
`eapply_user` rule. A dependency pinned to `${PV}` (`~cat/pkg-${PV}`,
`=cat/pkg-${PV}*`) whose partner does not exist at that version is a
**warning** — one of a coupled pair was bumped alone. Always exits 0 — the
findings are the output.

### `permissionDecision`: `ask` vs `defer`

The PreToolUse `safety-rm-check.sh` emits `permissionDecision: "ask"` when a
command would leave an overlay package with no ebuild (an explicit `rm`, an
expanded glob, or a recursive `rm` reaching a package), and nothing otherwise.
It never denies: a deliberate package drop is legitimate. Removing one old
version beside a newer one, temp and build directories, and a clean git
overlay checkout pass silently. `defer` is reserved for headless mode (`-p`
flag, v2.1.89+) and is **not** the right value for interactive "please confirm"
prompts.

### Hardening `rm` (fail-open hook + permission rule)

`safety-rm-check.sh` is a **best-effort guard rail, not a security boundary**:
the `if: "Bash(rm *)"` filter is fail-open and the script tokenizes on
whitespace, so quoting, `$()`, and `&&` chains can slip past it. For a hard
block, pair it with a permission `deny`/`ask` rule in your settings, e.g.:

```json
{ "permissions": { "ask": ["Bash(rm *.ebuild)", "Bash(rm -r *)"] } }
```

The hook still turns a glob it cannot expand (variables, quoting) into an
`ask` prompt as a backstop.

### Checkpointing caveat

Two limitations stack here, and together they mean **nothing this plugin
produces is recoverable with `/rewind`**:

1. Checkpoints **do not** track files changed by Bash commands (`rm`, `mv`,
   `cp`, `sed`) — only `Write`/`Edit`/`NotebookEdit`. A `Manifest` regenerated
   via `ebuild … manifest`, or an `.ebuild` copied with `cp`, is not undone.
2. Checkpoints **do not restore subagent edits** either. Per the
   [checkpointing docs](https://code.claude.com/docs/en/checkpointing), only a
   forked skill running in the foreground has its edits restored; for any other
   subagent, *"rewinding doesn't restore the edits. Use git to revert them."*

Since 0.5.0 writes run inline, so a `Write`/`Edit` of an ebuild is
checkpointed — but most of an overlay change still goes through Bash (`cp` for
a bump, `pkgdev manifest`, `pycargoebuild`, `egencache`), which is not. So
`/rewind` is not a safety net for overlay work. **Use git.** This is why the
plugin ships deterministic Manifest-staleness and rm-safety hooks instead of
relying on checkpoints.

### Recurring `pkgcheck` (opt-in)

There is one pkgcheck path: the **`pkgcheck-watch` monitor**, started on
`bentoo` skill invocation. It is **off by default** — each scan costs ~8–10 s of
CPU. Turn it on with the `pkgcheck_watch` userConfig option (or
`BENTOO_DEV_PKGCHECK_WATCH=1`). Monitor commands cannot receive
`${user_config.*}`, so the script reads the value from the environment or from
`pluginConfigs` in your Claude Code `settings.json`.

When on, it rescans only when the overlay's git state changed, notifies on
**new** ERROR-level findings, and appends each result to
`${CLAUDE_PLUGIN_DATA}/pkgcheck.log`. It **never scans a writable checkout in
place**: `pkgcheck scan` rewrites `metadata/md5-cache` in the tree it scans (it
once dirtied 40 files in a checkout another session was committing from), so a
writable overlay is mirrored into `${CLAUDE_PLUGIN_DATA}/pkgcheck-mirror`
(rsync, `.git` excluded) and the mirror is scanned.

A monitor is the native mechanism for this. The
[scheduled-tasks docs](https://code.claude.com/docs/en/scheduled-tasks) put it
plainly: a monitor *"avoids polling altogether and is often more token-efficient
and responsive than re-running a prompt on an interval."*

Tune the interval with `BENTOO_DEV_PKGCHECK_INTERVAL` (seconds, default 300).

If you do want a schedule that outlives the session, note that cloud
[Routines](https://code.claude.com/docs/en/routines) **cannot** serve this: they
run in a fresh clone with no access to your local overlay. Use a
**Desktop scheduled task** or `/loop`, both of which run on your machine.

---

## Helper scripts

Five scripts in `scripts/` do the checks that sessions kept improvising by
hand. All are bash, need **no root**, print `--help`, and are covered by bats
tests. The procedures call them; you can too.

| Script | What it proves | Ends with |
|---|---|---|
| `prove-build.sh <ebuild> [--until=unpack\|prepare\|configure\|compile\|install] [--path DIR] [--use FLAGS]` | The phases run, unprivileged, against the checkout. Private `PORTAGE_CONFIGROOT` (symlinked `/etc/portage`, real `make.conf`/`repos.conf`/`bashrc`), `FEATURES=-userpriv -usersandbox … unprivileged`, private `PORTAGE_TMPDIR`; extra PATH through the private `bashrc` | `VERDICT: PASS — STOPPED AT <phase> — not merged` / `VERDICT: FAIL in <phase>` |
| `pretend-resolve.sh [--overlay DIR] [--target python3_NN] <atom>…` | `emerge -pv` resolves with the overlay pointed at the checkout; `--target` asks for a Python target on each atom and flags atoms whose `PYTHON_COMPAT` lacks it | `RESOLVES` (0) / `NEEDS CHANGES` (2) / `UNSATISFIABLE` (1) |
| `egencache-checkout.sh [--revert] <overlay> <cat/pkg>…` | md5-cache regenerated for exactly those packages in the checkout; collateral rewrites listed and, with `--revert`, restored | exit 0, or 3 when out-of-scope changes remain |
| `refresh-crates.sh [--apply] <ebuild>` | `CRATES`/`GIT_CRATES` match the new `Cargo.lock` (`--apply`: `pycargoebuild -i` on the extracted source); a Go vendor/deps tarball matches `go.mod`/`go.sum` | `UP TO DATE` (0) / `STALE` (3) |
| `verify-distfile.sh <ebuild\|Manifest> [file]` | Every `SRC_URI` serves the Manifest's bytes: GET (never HEAD), size, BLAKE2B, SHA512; 404s and geo-redirects named, fallback URIs suggested | `VERDICT: PASS` (0) / `FAIL` (1) |

They write only to private temp directories (and, for the two that download,
the distdir), never merge anything, and never touch `/etc/portage`.

---

## Critical gotchas (reference)

The 21 must-know rules are centralised in `references/gotchas.md` and exposed
to the `qa-checker` sub-agent via the `bentoo-dev:gotchas` skill (preloaded via
`skills:` frontmatter, with `user-invocable: false`):

1. `eapply_user` mandatory in overridden `src_prepare`
2. `|| die` after fallible shell commands
3. KEYWORDS empty for `9999` live ebuilds
4. `S=` must match the extracted directory
5. SRC_URI rename with `->` for non-informative tarballs
6. `QA_PREBUILT` + `RESTRICT` for binary packages
7. Copyright on line 1, `EAPI=` first non-comment line
8. `thin-manifests` only contains DIST entries
9. `default` in `src_prepare` applies `PATCHES` + `eapply_user`
10. `MY_P` / `MY_PN` for upstream naming mismatches
11. `<stabilize-allarches/>` is grepped, not parsed — never write the literal token in `metadata.xml`, not even in a comment
12. A bump regenerates `CRATES` / Go vendor tarballs against the new lockfile
13. `<eclass>_src_prepare` already calls `eapply_user` — replacing it with `default` is the bug
14. `pkgcheck scan` writes md5-cache in a writable checkout
15. `egencache` needs `--repositories-configuration` pointing at the checkout
16. `pkgdev manifest` always gets an explicit target
17. Unprivileged builds ignore the caller's PATH (use `$PORTAGE_CONFIGROOT/etc/portage/bashrc`); a non-root gpkg records uid 1000
18. A compile-depth proof never reaches `src_install`
19. Packages pinned to each other by `${PV}` are bumped together
20. A new Python target needs every dependency to support it
21. Prove a distfile with GET + hash, never HEAD

### Overlay bookkeeping the procedures enforce

Two rules that are not ebuild syntax but silently rot an overlay, wired into
the `bump` and `clean` procedures:

- **`pkgdev manifest` always takes an explicit target.** With no target it
  rewrites the Manifest of the entire overlay.
- **`metadata/md5-cache` is regenerated per package after a bump**, when the
  overlay keeps one — otherwise the previous version's entry is orphaned and the
  litter grows with every bump. `egencache-checkout.sh --revert <overlay>
  <cat/pkg>` gives egencache a repos config whose `location` is the checkout
  (`portageq repos_config /` alone names the registered path) and a private
  `--config-root`, then reverts what it rewrote outside the package.

---

## CI / headless usage

The plugin is fully compatible with `claude -p` non-interactive mode. All hooks
read JSON payloads from stdin and degrade gracefully when invoked manually.

```bash
# Run QA on every modified ebuild in a PR:
claude -p "/bentoo-dev:bentoo run QA on $(git diff --name-only origin/main | grep '\.ebuild$' | xargs)" \
  --plugin-dir ./bentoo-dev \
  --permission-mode dontAsk \
  --allowedTools "Read Bash Glob Grep Agent" \
  --output-format json | jq -r '.result'

# Validate plugin manifest + components on every PR:
claude plugin validate ./bentoo-dev
```

> **Note on `--bare`**: this flag (Claude Code v2.1.81+) skips plugin loading
> entirely (along with hooks, skills, MCP, CLAUDE.md). It is therefore
> incompatible with `--plugin-dir` for invoking `/bentoo-dev:*` commands. For
> locked-down CI use `--permission-mode dontAsk` plus an explicit
> `--allowedTools` allowlist as above. Authentication must come from
> `ANTHROPIC_API_KEY`.

### Releases

Push a tag `vX.Y.Z` to trigger `.github/workflows/release.yml`, which validates
the plugin and runs `claude plugin tag .` (v2.1.118+) to publish to
marketplaces.

---

## Contributing

1. Add new overlay profiles under `assets/profiles/<name>.md`.
2. Add new templates under `assets/templates/`.
3. Update `evals/evals.json` and `evals/trigger-queries.json` whenever you add a new skill or change triggers.
4. Bump `version` in `.claude-plugin/plugin.json` (and `.claude-plugin/marketplace.json`) and update `CHANGELOG.md`.
5. Run the local gates: `bats tests/`, `shellcheck scripts/*.sh scripts/lib/*.sh scripts/gentoo-*`, `claude plugin validate .`.
6. A new message a **human** reads (a permission prompt, not hook context) gets an ID in **every** catalog in `scripts/lib/i18n.sh`; `bats tests/i18n.bats` fails otherwise. When you change `README.md`, update the translations (`README.<lang>.md`) or say in the PR that they lag.

---

## License

MIT — see `LICENSE`.
