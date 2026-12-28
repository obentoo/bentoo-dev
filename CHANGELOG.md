# Changelog

All notable changes to the `bentoo-dev` plugin are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and this
project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.5.1] — 2026-12-27

### Fixed

- **The Manifest gate blocked every turn on a complete Manifest** when upstream
  spells the version its own way (imagemagick-7.1.2.39 fetches
  `ImageMagick-7.1.2-39.tar.xz`). A version missing from the DIST lines is now
  only a suspicion: before reporting it, the reminder and the Stop gate ask
  Portage for the file names `SRC_URI` really gives and stay silent when the
  Manifest has them all. Only a suspected ebuild pays the 1-3 s this takes;
  without Portage the gate behaves as before.
- **`refresh-crates.sh` compared the wrong Cargo.lock.** It unpacked every
  non-crate distfile, GIT_CRATES archives (`*.gh.tar.gz`) included, and took the
  lexically first lock at the shallowest depth: for zed-1.32.0 that was
  `alacritty-<commit>/Cargo.lock` (287 crates vs 1462), for obscura
  `boringtun-<commit>/Cargo.lock`. Now only the main source archive is unpacked
  (the only one left after dropping crate/GIT_CRATES/vendor archives, else the
  one named `${P}.*`, else `${PN}-*`; anything else is refused with the
  candidates listed). The lock is the one nearest the source root; a same-depth
  tie goes to the directory the ebuild names (`pushd rustlib`), then to a
  `Cargo.toml` naming `${PN}` or an installed binary, else it is refused. Locks
  inside GIT_CRATES checkouts or `vendor/` never count. The chosen tarball and
  lock are printed with the reason.
- **`refresh-crates.sh --apply` failed on a Cargo workspace root**: pycargoebuild
  refuses a virtual manifest. It now runs on a member — the one named `${PN}`,
  else one building a binary the ebuild installs, else the first listed — and
  prints which. New helper `scripts/lib/cargo_pick.py` (stdlib `tomllib`; the
  TOML is parsed, never executed).
- **`pretend-resolve.sh --target` called python-single-r1 packages
  UNSUPPORTED.** It only set and read `PYTHON_TARGETS`; a python-single-r1
  ebuild (e.g. libopenshot-1.3.0, `PYTHON_COMPAT=( python3_{12..15} )`) shows
  `PYTHON_SINGLE_TARGET` instead. `--target` now also writes
  `PYTHON_SINGLE_TARGET: -* <impl>` and USE `python`, and accepts either group.
  When emerge prints neither, the resolved ebuild's `PYTHON_COMPAT` decides. A
  target the profile masks is reported as `MASKED`, and a single-target ebuild
  that lacks the target (now failing REQUIRED_USE) is still named UNSUPPORTED.

## [0.5.0] — 2026-12-05

Writes run inline, the hooks are rebuilt against 234 mined sessions, five
helper scripts replace recipes sessions kept improvising, and a `compat`
intent adds a Python target across many packages. Two rounds of work: the
first (2026-10-04, below the 0.5.0 sections) removes the writer sub-agents
and cuts hook cost; the second (2026-12) cuts the false positives that
remained.

### Added (0.5.0)

- **Helper scripts, no root, each with `--help` and bats tests** (stubbed
  Portage/network): `prove-build.sh` (phases up to `install` in a private
  `PORTAGE_CONFIGROOT`, PATH through the private `bashrc`, ends with
  `VERDICT: PASS — STOPPED AT <phase> — not merged`), `pretend-resolve.sh`
  (`emerge -pv` with the overlay pointed at the checkout; `--target python3_NN`;
  RESOLVES / NEEDS CHANGES / UNSATISFIABLE), `egencache-checkout.sh`
  (md5-cache for the given packages only; complete repos.conf plus a private
  `--config-root`, because the host profile may live in the synced copy;
  out-of-scope rewrites reported and `--revert`ed), `refresh-crates.sh`
  (Cargo.lock vs CRATES/GIT_CRATES, `--apply` runs `pycargoebuild -i` on the
  extracted source with a custom wget User-Agent; Go vendor/deps tarball vs
  go.mod/go.sum), `verify-distfile.sh` (GET every SRC_URI, never HEAD; size,
  BLAKE2B, SHA512; 404 and geo-redirect report; Gentoo filename-hash mirror
  fallback). Shared code: `scripts/lib/portage-root.sh`, `scripts/lib/fetchmap.py`.
- **`compat` intent** (`skills/bentoo/references/compat.md`): enumerate
  candidates, check dependencies first, read-only fan-out, edit bottom-up,
  verify with the resolver.
- **Pinned-partner lint**: `quick-lint.sh` / `qa-checker` warn when a
  `~cat/pkg-${PV}` / `=cat/pkg-${PV}*` partner is missing at that version (one
  of a coupled pair bumped alone); an `|| ( … )` group needs one alternative.
- **`pkgcheck_watch` userConfig** (default `false`).
- `scripts/python-compat.sh`: prints `PYTHON_COMPAT` with brace ranges and
  lists expanded (`python3_{12..15}`, `pypy3_{11..12}`, `python3_{14..15}{t,}`)
  without executing the ebuild; `--missing <impl> [--latest]` is the `compat`
  candidate search. On the bentoo tree `grep -L python3_15` returns 121 ebuilds,
  the helper 25.
- CI: a `bats` job in `validate.yml` (bats/jq/git installed only when missing),
  verified locally with `act -j bats` (118 tests). The workflow now declares
  `permissions: contents: read`, `persist-credentials: false` and
  `timeout-minutes` on both jobs.
- README install line: `/plugin install bentoo-dev --marketplace obentoo/bentoo-dev`
  (plus the two-step form for older Claude Code).
- Ten agnostic gotchas (#12–#21): stale CRATES/vendor tarballs, eclass
  `*_src_prepare`, pkgcheck writes md5-cache, egencache on a checkout, explicit
  `pkgdev manifest` targets, unprivileged PATH and uid 1000 gpkgs, compile-depth
  proofs, `${PV}`-pinned pairs, new Python targets, GET-not-HEAD.
- Tests: `tests/{egencache-checkout,prove-build,pretend-resolve,refresh-crates,verify-distfile,render-template,evals}.bats`
  plus one `hooks.bats` case per mined false-positive shape (112 tests total).
  Evals: 12 new cases; four stale hook cases rewritten.

### Fixed (0.5.0, from 234 mined sessions)

- **Manifest reminder** fired 1,030 times, ~13 justified. Bash targets are
  now what the command *wrote* (`sed -i`, redirects, cp/mv/install/`git mv`
  destinations, `tee`, `pycargoebuild -i/-o`), not any `.ebuild` token: no more
  reminders on `sed -n` (386) or on compound commands that only read an ebuild
  (337). An Edit counts only when it touches SRC_URI, a variable SRC_URI
  expands, a URL or a crate line (44). An empty `SRC_URI=""` owes no Manifest.
  The suggestion is `cd <root> && pkgdev manifest <cat/pkg>` (explicit target).
- **quick-lint**: SLOT/LICENSE assigned after `&&`/`||`/`{` count as set (the
  eclass and `if`-branch cases were fixed in the first round); on the bentoo
  tree the linter now reports 3 errors, all real.
- **safety-rm-check**: globs are expanded and judged per file (`rm foo-0.*.ebuild`
  beside foo-1.0 passes); a recursive `rm` of a clean git overlay checkout
  passes; temp and build dirs pass.
- **pkgcheck-watch** never scans a writable checkout in place (it rewrote
  md5-cache in a checkout another session used): it scans an rsync mirror.
- `manifest-failure-diagnose.sh` also handles `pkgdev manifest` and points at
  `verify-distfile.sh`.

### Changed (0.5.0)

- **`bin/` is gone; its three wrappers moved to `scripts/`**
  (`gentoo-ebuild-lint`, `gentoo-overlay-detect`, `gentoo-overlay-cache`), run as
  `${CLAUDE_PLUGIN_ROOT}/scripts/<name>`. claude.ai refuses a plugin with a
  `bin/` folder, which made `claude plugin validate . --strict` (and so CI)
  fail. They are no longer on the Bash tool's PATH.

- **`plugin.json` ships no personal maintainer defaults**: `maintainer_email`
  and `maintainer_name` are empty. With no email, `render-template.sh` writes
  `<!-- maintainer-needed -->` and says so on stderr; `create` asks.
- `PYTHON_COMPAT` examples and templates: `python3_{12..15}` (the most common
  value in `::gentoo`, checked against `_PYTHON_ALL_IMPLS`).
- Overlay-specific examples (cursor, kiro, "in this overlay") removed from the
  references; `qa-checker` no longer names an overlay's script and scans
  pkgcheck on a copy unless the checkout is the caller's.
- `hooks.json`: Bash file hooks also fire on `cat`/`tee`/`perl`/`git mv`/`pycargoebuild`.
- i18n: `rm.ask.orphan_dist` is gone (that prompt no longer exists);
  `rm.ask.last_ebuild`, `rm.ask.glob`, `rm.ask.recursive` in all five catalogs.
- Procedures `bump`/`create`/`edit`/`clean`/`qa` call the new scripts; the
  hand-written egencache recipe is replaced by `egencache-checkout.sh`.

### First round (2026-10-04, rebased onto 0.4.0)

Hook-cost and context-budget pass, measured against the bentoo overlay
(583 ebuilds) with `hyperfine`. A second round comes from one month of real
use (206 bentoo sessions, 2026-09-04 → 10-04): every change below marked
*(usage)* traces to defects or friction recorded in those sessions.

#### Breaking

- **Writes run inline; the four writer sub-agents are gone.** `ebuild-creator`,
  `ebuild-bumper`, `ebuild-editor` and `overlay-maintainer` are removed. Their
  protocols are now the step-by-step procedures in
  `skills/bentoo/references/{create,bump,edit,clean,bootstrap}.md`, which the
  router carries out in the main thread. Measured by the maintainer: a writer
  sub-agent first re-learns all the context the main thread already holds, and
  doing the write inline cut token use and total run time drastically. One
  month of bentoo use says the same: writer runs stopped at their turn limit and
  handed back partial work (creator 76 %, bumper 37 %), and the main agent kept
  bypassing them because "delegating would redo the whole investigation".
  Sub-agents stay for **reading and exploration**: `qa-checker`, plus parallel
  read-only fan-out (upstream versions, license surveys, parity sweeps).
- **No component sets `effort`** (router skill, `qa-checker`). Levels above the
  session default brought no measurable gain.
- **`ebuild-creator-validate.sh` removed.** Its `metadata.xml` check moved into
  the Stop gate (`manifest-stale-check.sh`), which now also covers inline
  creates. SubagentStop runs the same gate for every agent type, over what that
  subagent wrote; read-only agents make it a no-op.

#### Fixed (usage)

- **`safety-rm-check.sh` asked/denied on commands that removed no ebuild** —
  ~18 false blocks across the month: `rm -rf $PORTAGE_TMPDIR; ebuild x.ebuild
  clean install`, `diff …/x.ebuild`, `ls *.ebuild`, `/tmp/zed-gen.ebuild`, and
  `cp a.ebuild b.ebuild && git rm a.ebuild`. It now splits the command into
  simple commands, takes only `rm` / `git [-C dir] rm` operands, follows `cd`,
  ignores files outside an overlay, and counts ebuilds created earlier in the
  same command. Emptying a package now **asks** instead of denying: a
  deliberate package drop had to be run by hand.
- **The `ebuild-creator` SubagentStop check never ran.** Its matcher was
  `ebuild-creator`; plugin agents report `bentoo-dev:ebuild-creator` (verified
  live). 0 of 26 creator runs were validated. Superseded: the check now lives in
  the Stop gate, and SubagentStop no longer filters by agent name.
- **Stop gate blocked on other threads' work**: a package a subagent was still
  writing, or another concurrent session's untracked package. Touched-ebuild
  sets are now keyed by `session_id` and `agent_id`: Stop checks the main
  thread's writes, SubagentStop checks that subagent's. The `git status` source
  was dropped for the same reason.
- **`quick-lint.sh` false errors**: on bentoo's tree it reported 351 errors, 349
  false. Accepted now: an eclass `*_src_prepare` call (cmake, distutils-r1,
  xorg-3…); SLOT/LICENSE assigned by an inherited eclass, followed through the
  eclass's own `inherit`s (qt6-build, kernel-install, gstreamer-meson…); SLOT
  set inside an `if`; `LICENSE+=`; a `}` at column 0 inside a `sed` script.
  Remaining: 2 real errors (a comment above the copyright line).
- **`quick-lint.sh` missed an indented `KEYWORDS` in a live ebuild** set
  outside a `PV == 9999` branch.
- **`egencache` recipe (bump / clean procedures) targeted the wrong tree**: `portageq repos_config /` yields the registered location, not
  the checkout. The recipe now rewrites `location` for the repo and checks
  `git status` for entries rewritten outside the target.
- **`PYTHON_COMPAT=( python3_{11..14} )`** in 9 places: `python3_11` is in
  `_PYTHON_HISTORICAL_IMPLS`. Now `python3_{12..15}`, the most common value in
  `::gentoo` (checked against `_PYTHON_ALL_IMPLS` on 2026-12-05); drop
  `python3_15` when a dependency does not support it yet.

#### Changed (usage)

- **`qa-checker`** moves from haiku/low/10 turns to sonnet/30 turns: it stopped
  at its limit in 93 % of runs, and two of its PASS verdicts skipped the
  riskiest checks.
- **SessionEnd** removes the session's touched-ebuild sets, and any older than
  7 days.

#### Fixed

- **Stop gate never caught a bump on a thin-manifests overlay.** It compared
  mtimes and then discarded the result under `thin-manifests = true`, so
  `cp foo-1.0.ebuild foo-1.1.ebuild` without `ebuild … manifest` passed. The
  gate now asks whether a `DIST` line carries the new version's distfile
  (pinned commit, else `${PV}`). On bentoo's committed tree the check flags 4 of
  291 `SRC_URI` ebuilds (1.4 %), and only fires for ebuilds touched in the session.
- **Manifest reminder fired on every edit of any ebuild with `SRC_URI`**, including
  dependency edits that need no Manifest run. It now uses the same check.
- **`sed -n …`, and the source side of `cp`, were linted and "reminded".** Bash
  targets now count only when the command changed them (ctime ≤ 15 s).
- **Relative paths reported the package as `.`** and suggested a cwd-dependent
  `ebuild … manifest`; hook targets are now absolute.
- **GLEP citation:** Manifest hashes cite GLEP 74, not GLEP 84. GLEP 84
  (`package.mask` format) is now cited where it applies, in the `mask` intent.

#### Changed

- **`manifest-stale-check.sh` (Stop, every turn):** checks only the ebuilds the
  thread itself wrote, instead of grepping the whole tree. Inside bentoo it went from 251 ms to 11 ms per turn. Outside an overlay it
  no longer runs `find -maxdepth 4`, which took it from 117 ms to 4.6 ms in `$HOME`.
- **`monitor-pkgcheck.sh`:** the first scan records a baseline and emits one
  summary line. Later scans emit only new findings (capped at 20). Before, the
  first scan put 1,338 lines (~115 KB, 619 standing findings) into context. Scans
  now run only when HEAD or `git status` changed, at `nice`/`ionice` idle
  priority. Each scan costs about 8–10 s of CPU.
- **`ebuild-creator-validate.sh`:** one `find -mmin -5` instead of a `stat` per
  ebuild, which took it from 306 ms to 12 ms.
- **`hooks.json`:** the file hooks are split per tool and carry
  `if: Write(*.ebuild)` / `if: Edit(*.ebuild)`, so a non-ebuild write spawns no
  process. Verified live: an `if` rule matches only its own tool name, and only
  the bare `*.ebuild` form matches files outside the cwd.

#### Added

- `tests/hooks.bats`: 21 behavioural tests (Manifest + metadata gate,
  safety-rm, quick-lint, plugin layout, monitor), most replaying commands from
  real sessions.

## [0.4.0] — 2026-11-18

Translation release. The README and the one hook message a person reads are
now available in Spanish, Brazilian Portuguese, Russian and Simplified
Chinese. Everything the model reads stays English, deliberately.

### Added

- `README.pt-BR.md`, `README.es.md`, `README.ru.md`, `README.zh-CN.md`, with a
  language switcher at the top of every README. `README.md` stays the
  reference; each translation says so. Code blocks, commands, paths and
  identifiers are verbatim.
- `scripts/lib/i18n.sh`: plain-bash message catalogs keyed by ID, with named
  `{placeholders}` so a translation can reorder them. The language is chosen
  the way gettext does it: `LC_ALL` > `LC_MESSAGES` > `LANG` give the locale, a
  `C`/`POSIX` locale means English, otherwise the `LANGUAGE` list is tried
  first; anything without a catalog falls back to English. No gettext: the
  plugin comes from a marketplace, not a package manager, so there is no
  `/usr/share/locale` and no guarantee the binaries exist.
- `tests/i18n.bats`: every catalog has every ID and keeps every placeholder,
  locale selection and precedence, English fallback, and the localized
  `safety-rm-check.sh` output.
- `SECURITY.md`: scope, private vulnerability reporting, supported versions.

### Changed

- **`safety-rm-check.sh` `ask` reasons follow the user's locale.** Claude Code
  shows an `ask` reason in the user's permission prompt, so it is the text a
  person reads. `deny` reasons stay English: Claude Code hands those to the
  model, which has to act on them.

### Not translated, on purpose

Skills, agents, references, the output style, and every hook output the model
consumes — `additionalContext`, Stop/SubagentStop `block` reasons, monitor
lines, `bin/` tool output (on the Bash tool's `PATH`, so Claude reads it).
Translating a prompt makes the model worse at following it and helps no user.
The `statusMessage` spinner labels in `hooks/hooks.json` are human-facing but
static JSON; Claude Code offers no per-locale variant, so they stay English.

## [0.3.0] — 2026-09-09

Context-budget and hook-correctness release. The skill now injects a bounded
overlay summary instead of a verbatim dump, three silent hook defects are fixed,
and the shipped `bentoo` profile is realigned with the overlay's own
`CLAUDE.md`. All prose in the skill is now English.

### Breaking

- **`ebuild-creator` no longer runs under `isolation: worktree`.** It writes
  directly into the target overlay. A worktree branches from the repository's
  *default branch*, not the session HEAD, and never auto-merges — so the
  generated ebuild landed in a throwaway checkout instead of the overlay.
- **`overlay-maintainer` no longer declares `background: true`.** A background
  subagent loses `AskUserQuestion`, which the `--all` destructive-scope
  confirmation depended on. Confirmation moved to the inline router.
- **`scripts/scheduled-pkgcheck.sh` was removed.** The `pkgcheck-watch` monitor
  is the single pkgcheck path and absorbed its persistent log.
- **`detect-overlay.sh` defaults to `--summary`.** It previously dumped
  `metadata/layout.conf` and `profiles/package.mask` verbatim. Anything parsing
  the old output — including via `bin/gentoo-overlay-detect` — must pass
  `--full` to get it back.
- **Missing `SLOT` or `LICENSE` is now an error, not a warning**, per PMS (SLOT
  has no implicit default in EAPI 8). A pipeline treating `quick-lint.sh` as a
  gate will start failing ebuilds that previously passed. `LICENSE` is exempt
  for `virtual/*`, `acct-user/*` and `acct-group/*`, which install no files.

### Added

- Persistent `${CLAUDE_PLUGIN_DATA}/pkgcheck.log` written by the
  `pkgcheck-watch` monitor; tune the interval with
  `BENTOO_DEV_PKGCHECK_INTERVAL`.
- `experimental.cacheTtl: 1h` on `ebuild-creator` and `overlay-maintainer`.
- `scripts/overlay-context.sh` — serves the cached overlay summary to the skill,
  with `--full` for the verbatim `layout.conf` + `package.mask` dump that only
  the `clean` / `mask` intents need.
- `scripts/lib/hook-common.sh` — shared hook payload/target resolution.
- `quick-lint.sh --json` — batch report consumed by `qa-checker` so the seven
  mechanical checks cost no tokens. Adds a copyright-year warning.
- `egencache` handling: a bump step in `ebuild-bumper` and a `refresh-cache`
  mode in `overlay-maintainer`, for overlays that keep a `metadata/md5-cache`.
- `qa-checker` runs the overlay's own `check-*.sh` / `*-parity.sh` scripts when
  present — they catch failures that pass `pkgcheck` and merge cleanly.
- `bootstrap` eval and trigger-query coverage; seven hook evals for the
  behaviours fixed here.

### Changed

- The overlay summary gained `profile-formats`, `eapis-banned`,
  `eapis-deprecated` and the overlay's verification-script list;
  `detect-overlay.sh` now reads `profiles/eapi`, which is authoritative over
  `profile-eapi-when-unspecified`.
- `assets/profiles/bentoo.md` rewritten from the overlay's `CLAUDE.md`: the
  OpenRC-for-every-daemon rule, the inverted mask/unmask atom semantics under
  `profile-repo-deps`, `~arm64` as the default rather than the exception,
  `pkgdev manifest` requiring an explicit target, and the working rules
  (checkout is not what Portage reads; no sudo; one worktree per session).
- `bootstrap.md` no longer treats `profiles/categories` as mandatory.
- **The plugin is entirely in English**, including the trigger phrases in
  `when_to_use` and the fixtures in `evals/trigger-queries.json`. The
  Portuguese match strings that earlier versions carried were replaced by
  English ones of the same shape, not merely dropped, so trigger coverage is
  unchanged in count (33 phrases, 48 fixture queries). One consequence worth
  knowing: the skill no longer auto-triggers on a Portuguese instruction.
  Combined `description` + `when_to_use` also fell from 1,413 to 906 of the
  1,536-character budget, leaving room to add triggers later.
- **All 19 hook commands use exec form (`"args": []`)** — spawned directly with
  no shell, so a plugin path containing a space cannot break them. The reference
  requires shell-form paths to be double-quoted, which none were. Monitor
  commands remain shell-form and are now quoted.
- Every hook declares a `statusMessage`.
- README: overall version target corrected to **v2.1.259+**. It claimed
  v2.1.119+ while its own table listed a v2.1.163 feature, and v2.1.259 fixed
  `if:` conditions firing on unrelated Bash commands — six hooks depend on those.
- README: the checkpointing caveat now covers both halves. Rewind tracks neither
  Bash-modified files **nor subagent edits**, and every write in this plugin
  happens inside a subagent, so `/rewind` is not a safety net for overlay work.
- README: documented the eight-block `Stop` cap and
  `CLAUDE_CODE_STOP_HOOK_BLOCK_CAP`.
- README: every row of the minimum-version table verified against the upstream
  CHANGELOG. Exec-form hooks were listed at v2.1.163 with no source; the real
  entry is **v2.1.139**. `statusMessage` has no changelog entry and is now
  listed with no version rather than a guessed one, and the three rows that
  cannot be sourced (`bin/` auto-PATH, `displayName`, and the introduction of
  `permissionDecision: "ask"`) are marked unverified. The header line still
  claimed v2.1.119+ while the table said v2.1.259+; both now say v2.1.259+.
- Router `effort` lowered from `high` to `medium` — it classifies and delegates;
  the sub-agents declare their own.

### Fixed

Four defects below were found by building a package end to end — rendering it
from the plugin's own templates, fetching a real distfile, and running
`ebuild manifest clean unpack compile install` plus `pkgcheck`. None of them is
visible to static review.

- **Every generated file lacked a trailing newline.** `render-template.sh` wrote
  with `printf '%s'`. `pkgcheck` reports `NoFinalNewline: ebuild lacks an ending
  newline` on each one.
- **`<stabilize-allarches/>` in the metadata.xml template raised a spurious QA
  Notice on every build installing ELF files.** Portage greps `metadata.xml` for
  the literal token without parsing XML
  (`misc-functions.sh`), so commenting the example out did not hide it. The tag
  is now described in prose and the literal token appears nowhere in the
  template. Added as gotcha #11, since the `edit` path does not go through the
  template.
- **The metadata.xml template had inconsistent indentation**, reported by
  `pkgcheck` as `PkgMetadataXmlIndentation`. Now tab-only.
- **`render-template.sh --strict` could not render metadata.xml at all.** The
  commented-out example blocks carried `@@…@@` placeholders, so a perfectly
  valid file exited 2. The examples now use plain names.
- `ebuild-creator` is told to delete an unused variable line rather than render
  it as `IUSE=""`, which `pkgcheck` reports as `EmptyGlobalAssignment`.

- **The six `PostToolUse` hooks matched on `Bash(cp|mv|sed)` were silent
  no-ops.** They read `tool_input.file_path`, which a Bash payload never
  carries. The `ebuild-bumper` flow — whose Step 2 is `cp old.ebuild
  new.ebuild` — therefore ran with no lint and no Manifest reminder.
- **`eapply_user` was checked with a file-wide grep**, so any
  `--enable-default-foo` elsewhere in the ebuild satisfied it. Now scoped to the
  `src_prepare()` body.
- **`ebuild-creator-validate.sh` reported "validation passed" for zero packages
  examined.** It now distinguishes blocked / passed / inconclusive, and searches
  the subagent's cwd as well as the cached overlay root — `ebuild-creator`
  declares `isolation: worktree`, so its files never land in the cached root.
- `evals/*.json` referenced five skills removed in the v0.2.0 consolidation.
- README undercounted the intents (five, not six) and the hook events (5, not
  11), and its hooks table omitted `StopFailure` and `PreCompact`.

### Performance

| | Before | After |
|---|---:|---:|
| Context injected per skill invocation | 16,987 B | 1,387 B (−92%) |
| `Stop` hook, per turn (375-ebuild overlay) | 992 ms | 174 ms (−82%) |

Measured against `/var/db/repos/bentoo`. Stop-hook output verified identical to
the previous implementation on the real overlay and on thick/thin fixtures.

## [0.2.0] — 2026-06-28

Overlay-agnostic generalization, EAPI 9 support, and bug fixes. The plugin now
targets **any** active Gentoo overlay; conventions are derived from the detected
overlay's `metadata/layout.conf`, not its name.

### Fixed

- **Broken monitors.** `monitors/monitors.json` used `on-skill-invoke:ebuild-create`
  / `overlay-clean`, skills removed in the v0.1.2 consolidation — both never
  fired. Now target `on-skill-invoke:bentoo`, and are declared under
  `experimental.monitors` in the manifest.
- **`session-title.sh`** matched slash-commands removed in v0.1.2; rewritten for
  the single `bentoo` router.
- **`binary-appimage.ebuild`** reassigned `S=` inside `src_unpack` (no effect in
  EAPI 8); `S` is now global (`squashfs-root`) with a correct install/symlink.
- **`@@KEYWORDS@@` was a phantom** — mapped by `render-template.sh` but absent
  from every template, so `default_keywords` was silently ignored. Added to all
  templates.
- **`source-go.ebuild`** recommended the deprecated `EGO_SUM` (fatal QA notice)
  and used `== 9999` (exact) instead of `== *9999*`.
- **`metadata.xml`** left a literal `@@MAINTAINER_NAME@@` when the name was
  unset (invalid against the DTD); the renderer now drops the optional `<name>`.
- `source-python` dropped a redundant `test? ( … )` conflicting with
  `distutils_enable_tests`; cmake/meson renamed `EGIT_COMMIT` → `GIT_COMMIT` in
  the non-git-r3 branch; `binary-direct` `${A[0]}` → `${A}`.

### Changed (generalization)

- **`gstreamer-plugin.ebuild`** dropped the bentoo-only custom `gstreamer-meson`
  eclass for the official `gstreamer` eclass.
- **Overlay detection** (`detect-overlay.sh` / `cache-overlay.sh`) derives and
  caches `masters`, `thin-manifests`, `sign-manifests`, `manifest-hashes` from
  `layout.conf`; profile selection in `SKILL.md` is metadata-driven; `ls`/`cat`
  parsing replaced with globs. Cross-overlay `masters` are honoured.
- **References**: `cargo` no longer inherits the legacy `rust-toolchain`;
  EGO_SUM removed as a recommendation.
- **`ebuild-creator`** dropped redundant `disallowedTools: WebFetch` and the
  false "template enforces empty KEYWORDS" claim; honours the router-provided
  template (single source of template selection).

### Added

- **EAPI 9 support** (Council-approved 2025-12-14): templates render `EAPI=8`
  by default and accept `EAPI=9`; new `references/eapi9-migration.md`.
- **GLEP 68 metadata.xml**: `stabilize-allarches`, rich `<upstream>`
  (`bugs-to`/`doc`/`changelog`/`maintainer`), `longdescription`, `remote-id`
  type list.
- **GLEP 84 hash validation** in `qa-checker` (BLAKE2B+SHA512; flag deprecated
  hashes); SLOT is now an ERROR when missing (mandatory in EAPI 8+).
- **New `bootstrap` intent** (6th) to create an overlay from scratch
  (`profiles/repo_name`, `profiles/categories`, `metadata/layout.conf`);
  `references/bootstrap.md`.
- **`clean` intent** extended with `news` (GLEP 42), `updates`
  (pkgmove/slotmove), and `mask` modes.
- **New templates**: `source-pypi`, `virtual`, `acct-user`, `acct-group`, plus
  a GLEP 42 `news-item.txt`.
- **New references**: `eapi9-migration.md`, `keywords-arches.md`; expanded
  `eclass-guide.md` (`pypi`, `acct-user/group`, `udev`, `systemd`, `tmpfiles`,
  `fcaps`, `font`, `dist-kernel`, `xdg` vs `desktop`).
- **Hardening**: `safety-rm-check.sh` matches DIST versions as fixed strings,
  escalates recursive/globbed rm to `ask`, and documents its fail-open nature
  (README "Hardening rm"); `manifest-stale-check.sh` / `ebuild-creator-validate.sh`
  prune `.git` and the latter emits `additionalContext` on success (v2.1.163+).
- **Manifest**: `$schema`, `displayName`. **CI**: actions pinned by commit SHA,
  ShellCheck step, `claude plugin validate --strict`.
- **README**: overlay-agnostic note, "Hardening rm", checkpointing caveat,
  scheduling guidance for `scheduled-pkgcheck.sh`.

## [0.1.3] — 2026-04-28

### Added

- **Canonical Gentoo documentation index.** New `references/external-docs.md`
  — a curated, lazy-loaded index of upstream Gentoo documentation organised
  in 13 sections (foundational reading, variables/dependencies/USE flags,
  phase functions / EAPI / PMS, common mistakes, eclasses, Manifest /
  SRC_URI, overlay / repository format, QA tools, live ebuilds and patches,
  cross-compile / multilib, binary packages, GLEPs, and policy / governance).
  Encodes the rule "prefer **devmanual** (normative) over **wiki**
  (descriptive) when both exist; cite **PMS** for cross-package-manager
  behaviour."
- **Sub-agent fallback to canonical docs.** All five sub-agents
  (`ebuild-bumper`, `ebuild-creator`, `ebuild-editor`, `overlay-maintainer`,
  `qa-checker`) now end with a short "Canonical Gentoo Docs" section
  pointing at `${CLAUDE_PLUGIN_ROOT}/references/external-docs.md`. The
  `qa-checker` variant additionally instructs the agent to cite the
  canonical URL in findings rather than paraphrasing PMS / devmanual /
  pkgcheck rationale.
- **Topical reference preambles.** The four embedded references
  (`gotchas.md`, `eclass-guide.md`, `dependency-syntax.md`,
  `language-ecosystems.md`) gained a "Canonical references" block at the
  top with the most relevant upstream URLs for that topic and a pointer to
  the full index.
- **`skills/bentoo/SKILL.md`** now documents the index as the on-demand
  fallback when embedded knowledge is insufficient.

### Notes

- `external-docs.md` is consulted on demand (lazy-loaded) — it is **not**
  preloaded into sub-agent context. Embedded references
  (`gotchas.md`, `eclass-guide.md`, `dependency-syntax.md`,
  `language-ecosystems.md`) remain the primary source; the canonical index
  is a fallback for normative wording, uncommon eclass behaviour, and
  policy citations.

## [0.1.2] — 2026-04-27

### Changed

- **Single-skill API.** The five user-invocable skills (`/bentoo-dev:ebuild-create`,
  `/bentoo-dev:ebuild-bump`, `/bentoo-dev:ebuild-edit`, `/bentoo-dev:ebuild-qa`,
  `/bentoo-dev:overlay-clean`) have been consolidated into a single
  natural-language entry point: **`/bentoo-dev:bentoo "<instruction>"`**.

  The new skill receives a free-form instruction, classifies the intent
  (`create` / `bump` / `edit` / `qa` / `clean`), asks the user when ambiguous,
  loads the matching reference from `skills/bentoo/references/<intent>.md`,
  and delegates to the same five sub-agents that previously backed the
  individual skills (`ebuild-creator`, `ebuild-bumper`, `ebuild-editor`,
  `qa-checker`, `overlay-maintainer`). No sub-agent behavior changed.

  Migration:
  - `/bentoo-dev:ebuild-create dev-libs/foo 1.2.3` →
    `/bentoo-dev:bentoo "create dev-libs/foo 1.2.3 from <upstream>"`
  - `/bentoo-dev:ebuild-bump app-misc/bar 2.1` →
    `/bentoo-dev:bentoo "bump app-misc/bar to 2.1"`
  - `/bentoo-dev:ebuild-edit games-util/baz "add USE flag wayland"` →
    `/bentoo-dev:bentoo "add USE flag wayland to games-util/baz"`
  - `/bentoo-dev:ebuild-qa dev-libs/foo` →
    `/bentoo-dev:bentoo "run QA on dev-libs/foo"`
  - `/bentoo-dev:overlay-clean --all` →
    `/bentoo-dev:bentoo "clean the whole overlay"`

  Auto-trigger by natural-language description still works — saying
  *"bump mesa to 26.0.5"* or *"package XYZ from .deb"* invokes the new
  `bentoo` skill automatically because all triggers from the previous five
  skills were consolidated into its `description` and `when_to_use` fields.

- The internal `gotchas` skill (`user-invocable: false`) is unchanged and
  still preloaded by sub-agents.

### Removed

- `skills/ebuild-create/`, `skills/ebuild-bump/`, `skills/ebuild-edit/`,
  `skills/ebuild-qa/`, `skills/overlay-clean/`.

### Added

- `skills/bentoo/SKILL.md` — natural-language router with intent
  classification and disambiguation prompts.
- `skills/bentoo/references/{create,bump,edit,qa,clean}.md` — operational
  details per intent (loaded on demand via progressive disclosure, per the
  Claude Code skills authoring guidance).

## [0.1.1] — 2026-04-27

### Fixed

- `scripts/manifest-stale-check.sh` (Stop hook) no longer flags loose `.ebuild`
  files that live outside an overlay tree. The check now requires
  `metadata/layout.conf` in some ancestor directory before validating Manifest
  freshness. Eliminates false positives against the plugin's own
  `assets/templates/*.ebuild` files (and any other repo that keeps example
  ebuilds outside an overlay).

## [0.1.0] — 2026-04-27

Initial public release. Plugin claims conformance against Claude Code v2.1.119
spec (plugins-reference, sub-agents, skills, hooks, env-vars, tools-reference,
monitors, output-styles).

### Added

- `.claude-plugin/plugin.json` manifest with `userConfig` (5 fields, all carrying
  the required `type` / `title` / `description`):
  - `maintainer_email`, `maintainer_name`, `maintainer_type`, `default_keywords`,
    `preferred_overlay_path`.
  - `output-styles/` and `monitors/monitors.json` are loaded from their
    documented default locations — no explicit manifest keys needed.
- 5 namespaced skills under `skills/` with bilingual (PT/EN) triggers and
  `paths:` glob filters scoped to ebuild / metadata / Manifest / profiles /
  eclass files:
  - `/bentoo-dev:ebuild-create` — new ebuilds from upstream
    (source / `.deb` / AppImage / git).
  - `/bentoo-dev:ebuild-edit` — surgical changes with cross-file consistency.
  - `/bentoo-dev:ebuild-bump` — version bumps (standard or `_p<YYYYMMDD>`
    snapshot).
  - `/bentoo-dev:overlay-clean` — overlay-wide health.
  - `/bentoo-dev:ebuild-qa` — read-only validation
    (`agent: qa-checker`, `model: haiku`, `context: fork`).
- One internal preload skill `bentoo-dev:gotchas`
  (`user-invocable: false`) that exposes the 10 critical Gentoo gotchas via
  Bash injection so sub-agents preload them via `skills:` frontmatter
  instead of re-reading the file every turn.
- `Bash(...)` pre-approvals declared in every skill's `allowed-tools` to reduce
  permission prompts during common Gentoo workflows
  (`Bash(ebuild *)`, `Bash(pkgcheck *)`, `Bash(rm *)`, `Bash(cp *)`, etc.),
  using the canonical `Bash(<cmd> *)` prefix-match form documented under
  `/en/skills` and `/en/sub-agents`. Bare `Bash` is intentionally omitted to
  preserve least-privilege (a bare entry would silently approve any command).
- 5 sub-agents under `agents/` with `effort`, `maxTurns`, `color`, and
  `skills: [bentoo-dev:gotchas]` declared:
  - `qa-checker` — model `haiku`, low effort, 10 turns, color `green`,
    `disallowedTools: Write, Edit` for defence-in-depth.
  - `ebuild-bumper` — model `sonnet`, medium, 15 turns, color `yellow`.
  - `ebuild-editor` — high, 20 turns, color `cyan`.
  - `ebuild-creator` — high, 25 turns, color `blue`,
    `isolation: worktree` (cancelled runs leave the overlay untouched),
    `disallowedTools: WebFetch`.
  - `overlay-maintainer` — model `sonnet`, medium, 30 turns, color `orange`,
    `background: true`, `memory: project` (accumulates package-level knowledge
    across sessions).
- Canonical hooks at `hooks/hooks.json` covering all relevant lifecycle events:
  - `SessionStart` and `CwdChanged` → `cache-overlay.sh` writes
    `${CLAUDE_PLUGIN_DATA}/overlay.json` so skills don't re-detect on every
    turn (hook events introduced in v2.1.83).
  - `SessionEnd` → `cleanup-cache.sh` drops
    `${CLAUDE_PLUGIN_DATA}/overlay.json` when the session terminates so the
    next session redetects the overlay from scratch (long-lived caches like
    `pkgcheck-daily.log` are preserved).
  - `UserPromptSubmit` (v2.1.94+) → `session-title.sh` emits
    `hookSpecificOutput.sessionTitle` so any session that starts with
    `/bentoo-dev:*` is auto-renamed to `bentoo: <skill> <args>` in the
    session list.
  - `PreToolUse` `Bash` with two `if:` entries (`Bash(rm *)` and
    `Bash(git rm *)`) → `safety-rm-check.sh` emitting
    `hookSpecificOutput.permissionDecision: "deny"` (hard block when an rm
    would empty a package directory) or `"ask"` (orphan-DIST risk; prompt
    user). `permissionDecision` JSON shape introduced in v2.1.83. Split into
    two entries because pipe-OR is not a documented form for `if:`.
    Interactive value is `"ask"`; `"defer"` is reserved for headless `-p`
    mode (v2.1.89+).
  - `PostToolUse` `Write|Edit` → `quick-lint.sh` and `manifest-reminder.sh`
    (both emit `hookSpecificOutput.additionalContext`; exit 0).
  - `PostToolUse` `Bash` with `if: Bash(cp *)`, `if: Bash(mv *)`,
    `if: Bash(sed *)` filters → catches `.ebuild` edits made via shell
    that bypass `Write|Edit`.
  - `PostToolUseFailure` `Bash` → `manifest-failure-diagnose.sh` classifies
    `ebuild ... manifest` failures (network / checksum / 404 / permission)
    and emits `additionalContext` with targeted next-step guidance.
  - `SubagentStop` matched on `ebuild-creator` →
    `ebuild-creator-validate.sh` walks the cached overlay for
    newly-modified `.ebuild` files and emits `{decision:"block", reason}`
    if any package is missing `metadata.xml` or `Manifest`. Honours
    `stop_hook_active` loop guard.
  - `Stop` → `manifest-stale-check.sh` — deterministic Manifest staleness
    check that respects `thin-manifests = true` in `metadata/layout.conf`;
    no LLM call, no token cost per turn; canonical
    `{decision:"block", reason}` shape with `stop_hook_active` loop guard.
  - `StopFailure` (v2.1.78+) → `stopfailure-log.sh` logs API errors that
    terminate a turn (`rate_limit`, `authentication_failed`,
    `billing_error`, `invalid_request`, `server_error`,
    `max_output_tokens`, `unknown`) to
    `${CLAUDE_PLUGIN_DATA}/stop-failures.log` (TSV: timestamp, session_id,
    error_type, error_message). Auto-trims to the last 1000 lines. Useful
    for headless/CI runs where the operator otherwise can't tell why
    Claude stopped responding.
  - `PreCompact` (v2.1.105+) → `precompact-reinject-overlay.sh` reads the
    cached `${CLAUDE_PLUGIN_DATA}/overlay.json` and emits
    `hookSpecificOutput.additionalContext` so the active overlay name,
    root, and `thin-manifests` flag survive context compaction without
    re-running `detect-overlay.sh`. No-op when the cache is missing or
    `jq` is unavailable.
- `monitors/monitors.json` (v2.1.105) declaring two background monitors:
  - `portage-elog` — tails `/var/log/portage/elog/summary.log` while
    `ebuild-create` is active.
  - `pkgcheck-watch` — periodic `pkgcheck scan --keywords=error` against the
    cached overlay during `overlay-clean` runs.
- `output-styles/qa-report.md` — deterministic severity-prefixed format for
  QA reports (so CI/grep can parse them).
- `bin/` wrappers (auto-PATH via Claude Code v2.1.90+):
  - `gentoo-overlay-detect`, `gentoo-ebuild-lint`, `gentoo-overlay-cache`.
- `scripts/`:
  - `detect-overlay.sh`, `quick-lint.sh`, `manifest-reminder.sh`,
    `manifest-stale-check.sh`, `safety-rm-check.sh`, `cache-overlay.sh`,
    `monitor-elog.sh`, `monitor-pkgcheck.sh`.
  - `render-template.sh` — substitutes `@@VAR@@` placeholders; reads
    `CLAUDE_PLUGIN_OPTION_<KEY>` (the documented spec-current prefix); wired
    into the `ebuild-creator` agent protocol so all generated ebuilds get
    consistent header/maintainer substitution.
  - `plugin-data-dir.sh` — resolves `${CLAUDE_PLUGIN_DATA}` and creates the
    directory; use this for any future cache or persistent state.
  - `scheduled-pkgcheck.sh` — wireable into Claude Code's `/schedule` skill
    (e.g. daily at 09:00). Runs `pkgcheck scan --keywords=warning` against
    the cached overlay and appends to
    `${CLAUDE_PLUGIN_DATA}/pkgcheck-daily.log` (auto-trimmed to 5000 lines).
    No-ops gracefully without `pkgcheck` or overlay cache.
- 11 ebuild templates in `assets/templates/` (CMake, Meson, Autotools, Cargo,
  Go, Python, `.deb`, AppImage, binary direct, live+snapshot, GStreamer plugin)
  plus `metadata.xml`.
- 2 overlay profiles in `assets/profiles/` (`bentoo`, `default`).
- 4 reference docs in `references/` (`gotchas.md`, `eclass-guide.md`,
  `dependency-syntax.md`, `language-ecosystems.md`); `gotchas.md` is preloaded
  via the `bentoo-dev:gotchas` skill, the others are lazy-loaded by the
  agents that need them.
- Evals in `evals/evals.json` (17 cases) covering both skill outputs and
  deterministic hook behaviour: `safety-rm-check` deny/ask paths,
  `manifest-stale-check` block + thin-manifests skip, `session-title` rename,
  `ebuild-creator-validate` block on incomplete package, and
  `manifest-failure-diagnose` network classification. Trigger negatives in
  `evals/trigger-queries.json` (5 sets + global negatives).
- `.github/workflows/validate.yml` — runs `claude plugin validate` on every PR.
- `.github/workflows/release.yml` — on `v*.*.*` tags, validates and runs
  `claude plugin tag` (v2.1.118+) to publish the release to marketplaces.
- README: minimum-Claude-Code-versions matrix per feature; expanded hook
  table with all entries; section "permissionDecision: ask vs defer"
  clarifying the interactive vs headless semantics.
- `LICENSE` (MIT), `README.md`, `.gitignore` (excludes `.epic/`,
  `.claude/settings.local.json`).

### Notes

- **Persistent state convention**: any caching (overlay detection, pkgcheck
  snapshots, vendor tarballs, distfile metadata) MUST be written to
  `${CLAUDE_PLUGIN_DATA}` — never `${CLAUDE_PLUGIN_ROOT}`, which is wiped on
  every plugin update. Use `scripts/plugin-data-dir.sh` to resolve and create
  the path. The overlay cache (`overlay.json`) is the canonical example.
- Loadable via `claude --plugin-dir ./bentoo-dev` for local iteration.
- Recommended CI gate (now wired): `claude plugin validate` on every PR.
- `--bare` flag (Claude Code v2.1.81+) skips plugin loading entirely (along
  with hooks, skills, MCP, CLAUDE.md). It is therefore incompatible with
  `--plugin-dir` for invoking `/bentoo-dev:*` commands. For locked-down CI
  use `--permission-mode dontAsk` plus an explicit `--allowedTools` allowlist.
- The `bentoo-dev:gotchas` skill omits `disable-model-invocation: true` so the
  10 critical gotchas reach sub-agents declared via `skills:` frontmatter.
  Per Claude Code v2.1.x docs (`/en/sub-agents#preload-skills-into-subagents`),
  skills with `disable-model-invocation: true` are silently skipped when
  preloaded that way. `user-invocable: false` is retained so the skill stays
  out of the user `/` menu.
- `FileChanged` (v2.1.83) is intentionally not used: per
  `/en/hooks-reference` it accepts literal pipe-separated filenames, not
  globs, so coverage of shell-driven `.ebuild` edits is delivered via
  `PostToolUse` `Bash` matchers with `if:` filters instead.
