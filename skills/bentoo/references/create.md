# Reference: create

Procedure for the `create` intent (author a new ebuild) of the `bentoo` skill.
It runs **inline, in the main thread** — see "Why inline" in `SKILL.md`.

## Required arguments

- `<category/package>` (e.g. `dev-libs/foo`)
- `<version>` (e.g. `1.2.3` or `0_p20260427`)
- The upstream source (URL, git repo, .deb path, AppImage path)

If any is missing, ask the user before starting.

## Step 1 — Analyze upstream

Determine:
- Build system: cmake / meson / autotools (configure.ac) / cargo (Cargo.toml) /
  go (go.mod) / python (pyproject.toml, setup.py) / ruby / perl / makefile
- License: LICENSE, COPYING, or package metadata
- Homepage: canonical upstream URL
- Dependencies: runtime libs, build tools, optional features
- Exact version string to package

When several upstream facts are independent (latest version, license, deps of
a large tree), fan them out to read-only sub-agents in parallel — that is what
sub-agents are good at. The writing below stays here.

## Step 2 — Select the template

| Upstream                       | Template                       |
|--------------------------------|--------------------------------|
| CMake project                  | `source-cmake.ebuild`          |
| Meson project                  | `source-meson.ebuild`          |
| Autotools (configure.ac)       | `source-autotools.ebuild`      |
| Rust / Cargo.toml              | `source-cargo.ebuild`          |
| Go module / go.mod             | `source-go.ebuild`             |
| Python (PEP 517 / pyproject)   | `source-python.ebuild`         |
| Python from PyPI (pypi eclass) | `source-pypi.ebuild`           |
| Binary `.deb`                  | `binary-deb.ebuild`            |
| Binary direct download         | `binary-direct.ebuild`         |
| AppImage                       | `binary-appimage.ebuild`       |
| Live + snapshot dual-mode      | `live-snapshot.ebuild`         |
| GStreamer plugin               | `gstreamer-plugin.ebuild`      |
| `virtual/` package             | `virtual.ebuild`               |
| System user (acct-user)        | `acct-user.ebuild`             |
| System group (acct-group)      | `acct-group.ebuild`            |

All live under `${CLAUDE_PLUGIN_ROOT}/assets/templates/`. Read the template
before filling it in.

## Step 3 — Render the ebuild

```
${CLAUDE_PLUGIN_ROOT}/scripts/render-template.sh \
    "${CLAUDE_PLUGIN_ROOT}/assets/templates/<chosen>.ebuild" \
    --env \
    DESCRIPTION="..." HOMEPAGE="..." LICENSE="..." \
    --out "<overlay>/<category>/<package>/<package>-<version>.ebuild"
```

`render-template.sh` substitutes `@@YEAR@@`, `@@EAPI@@`, `@@MAINTAINER_*@@`,
`@@KEYWORDS@@` from the plugin `userConfig` (`CLAUDE_PLUGIN_OPTION_*`).
`@@EAPI@@` defaults to 8; export `EAPI=9` only when the overlay allows it
(`eapis-banned` / `eapis-deprecated` in `metadata/layout.conf`, and every
inherited eclass lists 9 in `@SUPPORTED_EAPIS`) — see
`references/eapi9-migration.md`.

Then fill in the package-specific parts (DEPEND/RDEPEND/BDEPEND, phase tweaks).

- **Delete a variable line rather than leaving it empty.** `IUSE=""`,
  `DEPEND=""` and friends are pkgcheck `EmptyGlobalAssignment`. Remove the
  surrounding blank line too, or you trade it for `DoubleEmptyLine`.
- A live (9999) ebuild carries no KEYWORDS; the live/snapshot template only
  keywords the non-9999 branch.

## Step 4 — metadata.xml

From `${CLAUDE_PLUGIN_ROOT}/assets/templates/metadata.xml`:
- `<maintainer type="…">` with `<email>` and `<name>` from
  `CLAUDE_PLUGIN_OPTION_MAINTAINER_EMAIL` / `_NAME` / `_TYPE`, falling back to
  the loaded overlay profile. The plugin ships these **empty**: when neither
  source gives an email, ask the user for one (or whether the package should
  be `maintainer-needed`). `render-template.sh` never invents one — with no
  email it writes `<!-- maintainer-needed -->` instead of the block, and says
  so on stderr.
- `<longdescription>` summarizing the package
- a `<use>` entry for every flag in IUSE
- `<upstream>` with the homepage / bug tracker when known

## Step 5 — Directory layout

Create `<category>/<package>/` under the overlay root the user named. Create
`files/` only when patches or auxiliary files are needed.

## Step 6 — Manifest

`cd <overlay-root> && pkgdev manifest <category>/<package>` (explicit target,
never bare), or `ebuild <path-to-ebuild> manifest` — must exit 0. On failure, fix SRC_URI or
network access before going on. The Stop hook blocks the turn while a written
ebuild still has no DIST entry for its version, or a package directory you
wrote has no `metadata.xml` / `Manifest`.

## Step 6b — Prove it (when asked)

`${CLAUDE_PLUGIN_ROOT}/scripts/verify-distfile.sh <ebuild>` (GET + hash for
every distfile), then `${CLAUDE_PLUGIN_ROOT}/scripts/prove-build.sh <ebuild>
--until=install` — no root, nothing merged; quote its `VERDICT:` line.

## Step 7 — Report

Every file created (absolute paths) and the key decisions: build system,
eclasses, USE flags, anything non-obvious. Suggest the `qa` intent next.

## References to load only when the situation applies

- Choosing an eclass → `${CLAUDE_PLUGIN_ROOT}/references/eclass-guide.md`
- Go, Rust, Java, Python, Ruby, Perl, Electron → `${CLAUDE_PLUGIN_ROOT}/references/language-ecosystems.md`
- USE-conditional / REQUIRED_USE / slot deps → `${CLAUDE_PLUGIN_ROOT}/references/dependency-syntax.md`
- Canonical Gentoo docs → `${CLAUDE_PLUGIN_ROOT}/references/external-docs.md`
