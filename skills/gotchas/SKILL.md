---
name: gotchas
description: >
  Reference card with the 21 critical Gentoo ebuild gotchas (eapply_user, || die,
  KEYWORDS for 9999, S=, SRC_URI rename, QA_PREBUILT/RESTRICT, header ordering,
  thin-manifests, default in src_prepare, MY_P/MY_PN, stabilize-allarches,
  stale CRATES/vendor tarballs, eclass *_src_prepare, pkgcheck md5-cache writes,
  egencache on a checkout, explicit pkgdev manifest targets, unprivileged
  builds, compile-depth proofs, ${PV}-pinned pairs, new Python targets,
  GET-not-HEAD distfile proof). Preloaded by the qa-checker sub-agent via the
  `skills:` frontmatter; it renders references/gotchas.md verbatim, so the two
  never drift.
user-invocable: false
---

```!
cat "${CLAUDE_PLUGIN_ROOT}/references/gotchas.md"
```
