# Reference: qa

Procedure for the `qa` intent (read-only ebuild validation) of the `bentoo` skill.

## Sub-agent

`qa-checker`

## Payload to sub-agent

Invoke `qa-checker` through the `Agent` tool with:

1. **Targets**: ebuild paths or a package directory (`<category/package>`)
2. **Run pkgcheck?**: `yes` by default when `pkgcheck` is on `PATH`
2b. **Overlay verification scripts**: the list of `check-*.sh` / `*-parity.sh`
   reported by the overlay context (when present) — the sub-agent must run them
3. **Output format**: structured `[ERROR|WARNING|INFO]` plus a closing summary

## Required arguments

Before delegating, make sure you have:
- `<target>`: an ebuild path, a package directory, or `--all` for the whole overlay

If the user does not specify, ask whether this is a single package or the whole overlay.

## Notes

- **Read-only**: never modify a file during this intent.
- The seven mechanical checks (EAPI, copyright header, copyright year,
  `eapply_user`, empty KEYWORDS on 9999, SLOT, LICENSE) come from
  `scripts/quick-lint.sh --json` in **a single batch call** — the sub-agent must
  not reproduce them by reading each ebuild with the model.
- QA is read-only, so it is the one intent that delegates: `qa-checker` gets a
  clean context for a whole-overlay audit and keeps the scan output out of the
  main thread. For one or two ebuilds you just wrote, running
  `quick-lint.sh --json` and `pkgcheck scan <cat>/<pkg>` inline is cheaper —
  you already hold the context a sub-agent would have to rebuild.

## Deeper checks (on request, or when a finding points there)

- Does it resolve? `${CLAUDE_PLUGIN_ROOT}/scripts/pretend-resolve.sh --overlay <checkout> =<cat>/<pkg>-<ver>`
- Do its distfiles download and match? `${CLAUDE_PLUGIN_ROOT}/scripts/verify-distfile.sh <ebuild>`
- Stale CRATES / Go vendor tarball? `${CLAUDE_PLUGIN_ROOT}/scripts/refresh-crates.sh <ebuild>`
- Does it build? `${CLAUDE_PLUGIN_ROOT}/scripts/prove-build.sh <ebuild> --until=install`
  (not read-only on disk — it uses a private work dir — but merges nothing)

Run `pkgcheck scan` only in a checkout you own: it rewrites md5-cache in the
tree it scans.

## Post-action

Present to the user:
- The structured finding list, grouped by severity
- Summary count: `N error(s), N warning(s), N info — PASS|FAIL`
- When `pkgcheck` is unavailable, suggest `emerge dev-util/pkgcheck`
