# Reference: compat

Procedure for the `compat` intent of the `bentoo` skill: add a new
implementation target — almost always a Python one, `python3_NN` — to
`PYTHON_COMPAT` across a set of packages, without leaving any of them
unresolvable. The read-only half fans out; every edit runs **inline, in the
main thread** (see "Why inline" in `SKILL.md`).

## Required arguments

- The target, e.g. `python3_15` (check it is in `_PYTHON_ALL_IMPLS` of
  `<gentoo>/eclass/python-utils-r1.eclass`; a name in
  `_PYTHON_HISTORICAL_IMPLS` is a removed target, not a new one)
- The scope: a list of `<category/package>`, a category, or `--all` (every
  ebuild of the overlay with a `PYTHON_COMPAT`)

Ask for whichever is missing. For `--all`, confirm before editing: it touches
many packages.

## Why the order matters

An ebuild that lists `python3_NN` is only installable for that target when
every `${PYTHON_USEDEP}` / `$(python_gen_cond_dep …)` dependency supports it
too — in the overlay **or** in `::gentoo`. Adding the target top-down produces
ebuilds that cannot be resolved for anyone who enables it. So: find out what
supports it already, then add it bottom-up, proving each step resolves.

## Step 1 — Enumerate candidates (read-only)

List the latest non-live ebuild of each package in scope whose `PYTHON_COMPAT`
lacks the target:

```
${CLAUDE_PLUGIN_ROOT}/scripts/python-compat.sh --latest --missing <target> <overlay-root or ebuilds/dirs>
```

It expands brace ranges and lists (`python3_{12..15}`, `pypy3_{11..12}`,
`python3_{14..15}{t,}`) without executing the ebuild. Do not use `grep -L
<target>` instead: every `python3_{12..15}` ebuild is a false candidate for it
(on one real overlay, 121 hits against 25 real candidates). Without `--missing`
it prints each ebuild's expanded list. Skip packages whose `::gentoo`
counterpart is newer — a version bump may be the better fix. Report the count.

## Step 2 — Check each candidate's dependencies (read-only, fan out)

For each candidate, list its Python dependencies (the atoms carrying
`${PYTHON_USEDEP}` / `${PYTHON_SINGLE_USEDEP}` or inside
`python_gen_cond_dep`) and classify every one:

| Dependency | Meaning |
|---|---|
| supports the target (overlay or `::gentoo`) | fine |
| in the candidate set itself | order it before the dependent package |
| supports it nowhere | **blocker**: report it; the dependent package waits |

Batch this into **read-only** sub-agents (`qa-checker`, or general sub-agents
given only the question and the package list) when the set is large; each
returns a table, not prose. Never let a sub-agent edit.

Then ask the resolver, which is the ground truth:

```
${CLAUDE_PLUGIN_ROOT}/scripts/pretend-resolve.sh --overlay <overlay-checkout> \
    --target <target> <cat/pkg> [<cat/pkg> ...]
```

It runs `emerge -pv` without root against a private config root in which the
overlay is the checkout, with `<atom> python_targets_<target>` for each atom:
`RESOLVES` (exit 0), `NEEDS CHANGES` (exit 2, emerge lists the USE changes on
dependencies — expected when they support the target but it is not enabled
yet), or `UNSATISFIABLE` (exit 1, emerge names the dependency that lacks it,
or the script reports an atom whose own `PYTHON_COMPAT` lacks the target —
emerge silently ignores a USE flag outside IUSE, so that case is checked on
the `PYTHON_TARGETS=` it prints).

Before any edit, run it on the **dependencies** (they must already support the
target); a candidate itself is `UNSUPPORTED` until Step 3 edits it. Run it on
the candidates again in Step 4.

## Step 3 — Edit, bottom-up

In dependency order, for each candidate that has no blocker:

- Extend `PYTHON_COMPAT` (keep the brace form: `python3_{12..14}` →
  `python3_{12..15}`). For a free-threaded variant (`python3_15t`) add it
  separately and only when upstream supports it.
- Do not touch `KEYWORDS`, deps or phases unless a dependency forces it; a
  needed version bound (`>=dev-python/foo-1.2[${PYTHON_USEDEP}]`) is part of
  the change.
- `PYTHON_COMPAT` does not change distfiles: no Manifest run is owed (the
  reminder hook stays silent for exactly this edit).
- Revision bump (`-r1`) only when the overlay's policy asks for one for
  `PYTHON_COMPAT` changes; `::gentoo` does not.

## Step 4 — Verify

1. `pretend-resolve.sh --target <target>` over the edited set: every package
   `RESOLVES` or `NEEDS CHANGES`; none `UNSATISFIABLE`.
2. `quick-lint.sh --json` over the edited ebuilds (one batch call).
3. `pkgcheck scan --cache=-git <cat/pkg>...` in a checkout you own (it rewrites
   md5-cache in the tree it scans).
4. When asked to prove a build: `prove-build.sh <ebuild> --until=install` with
   `--use "python_targets_<target>"`. A test-suite run is out of scope unless
   requested.
5. md5-cache, when the overlay ships it:
   `egencache-checkout.sh --revert <overlay> <cat/pkg>...`.

## Step 5 — Report

A table: package · old `PYTHON_COMPAT` · new · resolver verdict. Then the
blockers: each package left out, and the dependency (with its repository) that
does not support the target yet. Say which rung was used — "resolves" is not
"builds".
