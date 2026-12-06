# Gentoo Ebuild Gotchas

Common mistakes with concrete before/after examples. Each entry explains WHY it matters, not just what to do.

**Canonical references** (consult when you need normative wording or extra context):
- https://devmanual.gentoo.org/ebuild-writing/common-mistakes/index.html — devmanual list of common mistakes (authoritative).
- https://devmanual.gentoo.org/ebuild-writing/variables/index.html — special variables (S, KEYWORDS, IUSE, REQUIRED_USE, RESTRICT).
- https://devmanual.gentoo.org/ebuild-writing/installation-files/patching/index.html — `PATCHES`, `eapply`, `eapply_user`.
- https://wiki.gentoo.org/wiki/Repository_format/package/Manifest — Manifest2 format (relevant to gotcha #8).
- See `references/external-docs.md` for the full index.

---

## 1. eapply_user in src_prepare

**Rule**: If you override `src_prepare()`, you MUST call `default`, `eapply_user`,
or the inherited eclass's own `<eclass>_src_prepare` (see gotcha #13).

**Why it matters**: Without it, user patches from `/etc/portage/patches/` are silently ignored. The user gets no error — their patches just don't apply. This is a QA violation and breaks a core Portage feature.

```bash
# WRONG — user patches in /etc/portage/patches/ are silently dropped
src_prepare() {
    eapply "${FILESDIR}/my-fix.patch"
}

# RIGHT — call default (applies PATCHES array + eapply_user automatically)
src_prepare() {
    default
}

# RIGHT — or call eapply_user explicitly when you need custom ordering
src_prepare() {
    eapply "${FILESDIR}/my-fix.patch"
    eapply_user
}
```

**Note**: `default` in `src_prepare` applies the `PATCHES` array AND calls `eapply_user`. You don't need to iterate `PATCHES` manually. See gotcha #9.

---

## 2. || die After Fallible Commands

**Rule**: In EAPI 8, Portage builtins (`econf`, `emake`, `dobin`, etc.) auto-die on failure. Shell commands (`cp`, `mv`, `sed`, `rm`, `find`, `chmod`, `grep`) do NOT — add `|| die` after them.

**Why it matters**: A failing `cp` or `sed` during `src_install` will silently produce a broken or incomplete installation. Portage will report success while the package is broken.

```bash
# WRONG — cp failure is silently ignored
src_install() {
    cp -ar "${S}/." "${D}/opt/foo/"
    sed -i 's/updateUrl//' resources/product.json
}

# RIGHT
src_install() {
    cp -ar "${S}/." "${D}/opt/foo/" || die
    sed -i 's/updateUrl//' resources/product.json || die
}
```

**Common shell commands that need `|| die`**: `cp`, `mv`, `rm`, `sed`, `awk`, `chmod`, `find` (when used for side effects), `pushd`, `popd`, `mkdir`.

**Pipelines**: `cmd_a | cmd_b || die` only checks `cmd_b`. In EAPI 9 use the new
`pipestatus` builtin to die if any stage fails. See `eapi9-migration.md`.

---

## 3. KEYWORDS Empty for Live Ebuilds

**Rule**: Ebuilds with `PV=9999` must have `KEYWORDS=""` or no KEYWORDS line at all. Never keyword a live ebuild.

**Why it matters**: Live ebuilds fetch from HEAD of a VCS repo — they are by definition unstable and untested. Keyworded live ebuilds would appear in stable/testing package selection, causing users to accidentally install unreproducible packages.

```bash
# WRONG — in a 9999 ebuild
KEYWORDS="~amd64"

# RIGHT
KEYWORDS=""

# Also RIGHT — omit KEYWORDS entirely for live ebuilds
# (no KEYWORDS line at all)
```

**Standard dual live/snapshot pattern** (real-world example: vulkan-headers):
```bash
if [[ ${PV} == *9999* ]]; then
    EGIT_REPO_URI="https://github.com/KhronosGroup/${MY_PN}.git"
    inherit git-r3
    # No KEYWORDS — live ebuild
else
    EGIT_COMMIT="afe9eb980aa928a66d1c9c06f38c55dd59868720"
    SRC_URI="https://github.com/KhronosGroup/${MY_PN}/archive/${EGIT_COMMIT}.tar.gz -> ${P}.tar.gz"
    KEYWORDS="amd64 arm arm64 ~hppa ~loong ppc ppc64 ~riscv x86"
    S="${WORKDIR}/${MY_PN}-${EGIT_COMMIT}"
fi
```

---

## 4. S= Must Match Extracted Directory

**Rule**: When upstream tarball extracts to a non-standard directory name, set `S=` accordingly.

**Why it matters**: If `S` doesn't match the extracted directory, `src_configure` will fail immediately with a confusing "No such file or directory" error, not an obvious "wrong directory name" message.

```bash
MY_PN=Vulkan-Headers   # upstream uses capital letters

# For pinned commit snapshots:
S="${WORKDIR}/${MY_PN}-${EGIT_COMMIT}"

# For tarballs with version format differences:
MY_P="${P/_/-}"         # convert Portage _ to upstream -
S="${WORKDIR}/${MY_P}"

# For .deb packages unpacked with unpacker eclass:
S="${WORKDIR}"          # deb extracts in-place, no subdirectory
```

**Real example** (docker-buildx):
```bash
# Upstream tarball extracts to buildx-0.33.0, not docker-buildx-0.33.0
S=${WORKDIR}/${P#docker-}   # strips "docker-" prefix
```

---

## 5. SRC_URI Rename With ->

**Rule**: When upstream tarball has a non-informative name (commit hash, generic "source.tar.gz"), rename it with `->`.

**Why it matters**: Distfiles are stored in `/var/cache/distfiles/` by filename. A file named `afe9eb9.tar.gz` from one project will collide with a completely different project's file of the same name. Renaming to `${P}.tar.gz` ensures uniqueness and human-readability.

```bash
# WRONG — commit hash filename; collides if two packages use same commit prefix
SRC_URI="https://github.com/foo/bar/archive/${COMMIT}.tar.gz"

# RIGHT — rename to package-version.tar.gz
SRC_URI="https://github.com/foo/bar/archive/${COMMIT}.tar.gz -> ${P}.tar.gz"

# RIGHT — per-arch rename (a proprietary Electron editor shipped as .deb)
SRC_URI="
    amd64? (
        https://downloads.example.com/production/${BUILD_ID}/linux/x64/deb/amd64/deb/fooeditor_${PV}_amd64.deb
            -> ${P}-amd64.deb
    )
    arm64? (
        https://downloads.example.com/production/${BUILD_ID}/linux/arm64/deb/arm64/deb/fooeditor_${PV}_arm64.deb
            -> ${P}-arm64.deb
    )
"
```

---

## 6. QA_PREBUILT and RESTRICT for Binaries

**Rule**: Pre-compiled packages need `QA_PREBUILT` to suppress soname/stripping QA warnings, and `RESTRICT` to prevent stripping and mirroring.

**Why it matters**: Without `QA_PREBUILT`, Portage will fail QA checks on pre-built binaries (missing soname, wrong RPATH, etc.). Without `RESTRICT="strip"`, Portage will strip debug symbols from the binary, potentially breaking it. Without `RESTRICT="mirror"`, the binary may be mirrored to Gentoo mirrors (which is not allowed for proprietary binaries).

```bash
# For a package installing everything as prebuilt (e.g., fooeditor, bareditor):
QA_PREBUILT="*"
RESTRICT="bindist mirror strip"

# For a package with only specific prebuilt files (e.g., the bareditor ebuild):
QA_PREBUILT="
    opt/bareditor/bareditor
    opt/bareditor/chrome_crashpad_handler
    opt/bareditor/chrome-sandbox
    opt/bareditor/lib*.so*
"
RESTRICT="mirror strip bindist"
```

**Note**: `bindist` means the package cannot be distributed in binary form (e.g., it has a proprietary license). `mirror` means Portage won't mirror the distfile. `strip` means Portage won't strip debug symbols.

---

## 7. Copyright + EAPI Ordering

**Rule**: Copyright header MUST be line 1. EAPI MUST be the first non-comment, non-blank line.

**Why it matters**: Portage parses EAPI before fully evaluating the ebuild. If EAPI is not first (after comments/blanks), Portage may assume EAPI 0 or fail to parse the ebuild correctly. This is a hard QA requirement.

```bash
# CORRECT ordering — always exactly this:
# Copyright 1999-2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

inherit some-eclass

DESCRIPTION="..."
```

```bash
# WRONG — EAPI after inherit or other assignments
inherit cmake
EAPI=8

# WRONG — missing copyright header
EAPI=8
```

**Copyright year**: Use the current year when creating a new ebuild. When modifying existing ebuilds, update the year range if needed (e.g., `1999-2025` -> `1999-2026`).

---

## 8. thin-manifests

**Rule**: In git-based overlays with `thin-manifests = true`, Manifests only contain DIST entries (checksums for remote distfiles). No EBUILD/AUX/MISC entries.

**Why it matters**: With `thin-manifests`, git itself tracks local file integrity. Adding EBUILD/AUX entries is redundant, bloats the Manifest, and causes `pkgcheck` warnings.

```
# CORRECT thin Manifest — only DIST entries:
DIST fooeditor-3.0.9-amd64.deb 123456789 BLAKE2B abc123... SHA512 def456...
DIST fooeditor-3.0.9-arm64.deb 98765432 BLAKE2B 789abc... SHA512 012def...

# WRONG — full Manifest with EBUILD entries:
EBUILD fooeditor-3.0.9.ebuild 4567 BLAKE2B ...
DIST fooeditor-3.0.9-amd64.deb 123456789 BLAKE2B ...
AUX fix.patch 890 BLAKE2B ...
```

Update the Manifest with an explicit target, from the overlay root:
`pkgdev manifest <cat/pkg>` (or `ebuild <path>.ebuild manifest`). See gotcha #16.

**Check overlay config**: `metadata/layout.conf` should contain `thin-manifests = true` for git overlays.

---

## 9. default in src_prepare

**Rule**: Calling `default` in `src_prepare` automatically applies the `PATCHES` array AND calls `eapply_user`. Do not iterate `PATCHES` manually.

**Why it matters**: Manually calling `eapply` in a loop on `PATCHES` skips `eapply_user`. Using `default` is the correct, idiomatic, and complete way to apply patches.

```bash
# WRONG — manual loop skips eapply_user
PATCHES=( "${FILESDIR}/${PN}-fix.patch" )
src_prepare() {
    for p in "${PATCHES[@]}"; do
        eapply "${p}"
    done
}

# WRONG — eapply on the array, still skips eapply_user
src_prepare() {
    eapply "${PATCHES[@]}"
}

# RIGHT — default handles PATCHES array + eapply_user
PATCHES=(
    "${FILESDIR}/${PN}-fix-build.patch"
    "${FILESDIR}/${PN}-gcc15.patch"
)

src_prepare() {
    default
    # Additional modifications after patches...
    sed -i 's/hardcoded-path/correct-path/' src/config.h || die
}
```

---

## 10. MY_P/MY_PN When Upstream Naming Differs

**Rule**: When upstream uses a different package name or version format than Portage's `${PN}/${PV}`, use `MY_PN`/`MY_P` variables to bridge the gap.

**Why it matters**: Portage normalizes package names to lowercase with hyphens. Upstream may use CamelCase, underscores, or different version separators. Without `MY_PN`/`MY_P`, `S=` and `SRC_URI` will point to non-existent paths.

```bash
# Upstream uses CamelCase name:
MY_PN=Vulkan-Headers   # upstream: Vulkan-Headers, Portage: vulkan-headers

# Upstream uses underscores where Portage uses hyphens (or vice versa):
MY_P="${P/_/-}"        # convert portage _ to upstream -
# e.g., foo-bar_1.2.3 -> foo-bar-1.2.3

# Upstream version has rc/pre notation differently:
MY_PV="${PV/_rc/rc}"  # convert portage _rc1 to upstream rc1

# Combined:
MY_PN=Vulkan-Headers
MY_P="${MY_PN}-${PV}"
SRC_URI="https://github.com/KhronosGroup/${MY_PN}/archive/v${PV}.tar.gz -> ${P}.tar.gz"
S="${WORKDIR}/${MY_P}"

# For pinned commit (snapshot ebuilds):
EGIT_COMMIT="afe9eb980aa928a66d1c9c06f38c55dd59868720"
S="${WORKDIR}/${MY_PN}-${EGIT_COMMIT}"
```

---

## 11. `<stabilize-allarches/>` in metadata.xml, even commented out

**Rule**: Never write the literal `<stabilize-allarches/>` token in a
`metadata.xml` unless the package genuinely installs no ELF files — not in a
comment, not as an example, not in explanatory prose.

**Why it matters**: Portage does not parse the XML for this check. It greps:

```bash
# /usr/lib/portage/python3.14/misc-functions.sh
if grep -qs '<stabilize-allarches/>' "${EBUILD%/*}/metadata.xml"; then
        eqawarn "QA Notice: <stabilize-allarches/> found on package installing ELF files"
fi
```

A comment-blind `grep` means an XML comment does not hide it. The element is
invisible to every real parser and still fires the warning, so the file looks
correct while every build of a compiled package emits a spurious QA Notice.

```xml
<!-- WRONG — fires the notice on every build that installs an ELF file -->
<!--
<stabilize-allarches/>
-->

<!-- RIGHT — name the element in prose, never as the literal token -->
<!-- For an arch-independent package, add a self-closing
stabilize-allarches element here. -->
```

This one only surfaces at install time, which is exactly what the plugin's
`portage-elog` monitor watches for. `pkgcheck` does not catch it.

---

## 12. A bump must regenerate CRATES / Go vendor tarballs

**Rule**: Bumping a Rust or Go package is not "change PV, refresh the Manifest".
`CRATES` (and `GIT_CRATES`) must be regenerated against the **new** `Cargo.lock`;
a Go ebuild that ships a vendor/deps tarball needs a new one whenever `go.sum`
changed.

**Why it matters**: Cargo and Go build offline in Portage. A `CRATES` list copied
from the previous version fails in `src_compile` with `no matching package named
'<crate>' found` or `failed to select a version for the requirement`, one crate
at a time. A byte-identical lock between two versions only proves the source did
not change — never that the ebuild ever matched it, so a stale list survives
bump after bump.

```bash
# Unpack the NEW source, then let pycargoebuild rewrite CRATES in place.
# It needs the extracted source directory, not the tarball.
pycargoebuild -i foo-1.2.ebuild /path/to/foo-1.2
```

`scripts/refresh-crates.sh <ebuild>` does the unpack, the Cargo.lock-vs-CRATES
diff, the pycargoebuild call, and flags a Go ebuild whose `go.sum` changed.

---

## 13. `<eclass>_src_prepare` already calls `eapply_user`

**Rule**: When an ebuild calls `cmake_src_prepare`, `distutils-r1_src_prepare`,
`xdg_src_prepare` and the like inside its `src_prepare()`, that call already
applies `PATCHES` and runs `eapply_user`. Do not "fix" it by replacing it with
`default`.

**Why it matters**: `default` runs only the base-PMS phase. Replacing
`cmake_src_prepare` with `default` drops the eclass's own preparation (CMake
policy fixes, build-dir setup) — the replacement is the bug, not the fix.

```bash
# RIGHT — the eclass phase handles PATCHES + eapply_user
src_prepare() {
    sed -i -e '/-Werror/d' CMakeLists.txt || die
    cmake_src_prepare
}
```

---

## 14. `pkgcheck scan` writes md5-cache in a writable checkout

**Rule**: Run `pkgcheck scan` only in a checkout you own (your worktree), or in a
copy. Afterwards check `git status --short metadata/md5-cache/`.

**Why it matters**: pkgcheck regenerates `metadata/md5-cache` entries for the
tree it scans. In a checkout another session is committing from, those
rewritten cache files end up in someone else's commit. The plugin's
`pkgcheck-watch` monitor therefore scans a private mirror, never in place.

---

## 15. `egencache` needs `--repositories-configuration` pointing at the checkout

**Rule**: To regenerate md5-cache in a git checkout, pass a complete repos.conf
whose `location` for the overlay is the checkout, and limit it to the packages
you changed:

```bash
${CLAUDE_PLUGIN_ROOT}/scripts/egencache-checkout.sh <overlay-path> <cat/pkg>...
```

**Why it matters**: The overlay registered in `/etc/portage/repos.conf` usually
points at the synced copy (e.g. `/var/db/repos/<name>`), not your checkout.
`PORTAGE_CONFIGROOT` and `PORTAGE_REPOSITORIES` are ignored by `egencache`; only
`--repositories-configuration` works, and it must include the master
(`gentoo`), or egencache deletes cache entries and still exits 0. Even with a
package filter it can rewrite unrelated entries (reordered `_eclasses_`), so
review `git status` and revert what is out of scope.

---

## 16. `pkgdev manifest` always gets an explicit target

**Rule**: `cd <overlay> && pkgdev manifest <cat/pkg>`, never a bare
`pkgdev manifest`.

**Why it matters**: With no target, pkgdev works on everything under the current
directory — at the overlay root that rewrites (and fetches for) every Manifest
in the tree. It also refuses to run outside a repository (`not in ebuild repo`),
so the `cd` is part of the command.

---

## 17. Unprivileged builds: PATH is ignored, and a non-root gpkg records uid 1000

**Rule**: To change `PATH` (or any environment) for an unprivileged
`ebuild … <phase>` run, put it in `$PORTAGE_CONFIGROOT/etc/portage/bashrc` of a
private config root; and always `ebuild … clean <phase>`.

**Why it matters**: `PATH=… ebuild …` and `PREROOTPATH` do not reach the ebuild
environment, and without `clean` Portage resumes the saved `temp/environment`,
so neither the new PATH nor an edited ebuild is re-read — "it failed again" is
then the environment, not your fix. A binary package built without root records
the building user's uid/gid (typically 1000) on every file; never publish such a
gpkg to a binhost others install from. `scripts/prove-build.sh` sets the private
config root up for you.

---

## 18. A compile-depth proof never reaches `src_install`

**Rule**: Report what a build proof actually ran: "compiled" is not "installs".

**Why it matters**: `ebuild … compile` stops before `src_install`, where
`dobin`/`doins` paths, `QA_PREBUILT`, file collisions and pre-stripped-binary QA
fail. A PASS at compile depth says nothing about those. Prove installs with
`--until=install` (still not merged), and say "STOPPED AT <phase> — not
merged" rather than "works".

---

## 19. Packages pinned to each other by `${PV}` are bumped together

**Rule**: When an ebuild depends on `~cat/b-${PV}` or `=cat/b-${PV}*` (a
library and its bindings, a `-bin` and its data package, mesa and mesa_clc),
bump the pair in the same change.

**Why it matters**: Bumping only one side makes the new version uninstallable —
the dependency names a version that does not exist. `quick-lint.sh` warns when
the overlay lacks the pinned partner at that version.

---

## 20. A new Python target needs every dependency to support it

**Rule**: Before adding `python3_NN` to `PYTHON_COMPAT`, check that each
`${PYTHON_USEDEP}` / `$(python_gen_cond_dep …)` dependency already supports it,
in the overlay or in `::gentoo`. Work through the set bottom-up.

**Why it matters**: The ebuild becomes unresolvable for anyone enabling the new
target (`python_targets_python3_NN` USE dependencies cannot be satisfied), and
pkgcheck reports it only with the right profiles. The `compat` intent of the
`bentoo` skill walks this check with `scripts/pretend-resolve.sh`.

---

## 21. Prove a distfile with GET + hash, never HEAD

**Rule**: To show a `SRC_URI` works, download it and compare size and hash with
the Manifest:

```bash
${CLAUDE_PLUGIN_ROOT}/scripts/verify-distfile.sh <ebuild>
```

**Why it matters**: `curl -I` can return 200 from a CDN edge or a geo-redirect
while the actual GET returns 404 from a mirror without the file, or a stale /
truncated copy with a different hash. Only the downloaded bytes prove the URI.

