"""Read Cargo.toml files for refresh-crates.sh (TOML is parsed, never executed).

Usage:
  python3 -I cargo_pick.py names <Cargo.toml>
      Print the package name and every [[bin]] name, one per line (nothing for
      a virtual manifest).
  python3 -I cargo_pick.py member <dir> <PN> [<binary>...]
      When <dir>/Cargo.toml is a workspace root without [package] (a virtual
      manifest, which pycargoebuild refuses), print `<member-dir>\t<reason>`
      for the member to run pycargoebuild on: the one whose package or
      directory is named <PN>, else one building a <binary> the ebuild
      installs, else the first listed member. Exit 3 when <dir> is not a
      virtual workspace root, 1 when it lists no usable member.
"""

import glob
import os
import sys
import tomllib
from typing import Any


def load(path: str) -> dict[str, Any]:
    with open(path, "rb") as fh:
        return tomllib.load(fh)


def names(manifest: dict[str, Any]) -> list[str]:
    out = []
    pkg = manifest.get("package")
    if isinstance(pkg, dict) and isinstance(pkg.get("name"), str):
        out.append(pkg["name"])
    for b in manifest.get("bin", []) or []:
        if isinstance(b, dict) and isinstance(b.get("name"), str):
            out.append(b["name"])
    return out


def members(root: str, ws: dict[str, Any]) -> list[str]:
    """Listed members in order, globs expanded, excludes dropped."""
    excluded = {os.path.normpath(e) for e in ws.get("exclude", []) or []}
    out: list[str] = []
    for pattern in ws.get("members", []) or []:
        if not isinstance(pattern, str):
            continue
        hits = sorted(glob.glob(pattern, root_dir=root)) if glob.has_magic(pattern) else [pattern]
        for rel in hits:
            rel = os.path.normpath(rel)
            if rel in excluded or rel in out:
                continue
            if os.path.isfile(os.path.join(root, rel, "Cargo.toml")):
                out.append(rel)
    return out


def member(root: str, pn: str, bins: list[str]) -> int:
    manifest = load(os.path.join(root, "Cargo.toml"))
    ws = manifest.get("workspace")
    if not isinstance(ws, dict) or "package" in manifest:
        return 3
    listed = members(root, ws)
    if not listed:
        return 1
    info: list[tuple[str, list[str]]] = []
    for rel in listed:
        try:
            info.append((rel, names(load(os.path.join(root, rel, "Cargo.toml")))))
        except (OSError, tomllib.TOMLDecodeError):
            info.append((rel, []))
    for rel, ns in info:
        if pn in ns[:1] or os.path.basename(rel) == pn:
            print(f"{rel}\tpackage or directory named {pn} (PN)")
            return 0
    for b in bins:
        for rel, ns in info:
            if b in ns:
                print(f"{rel}\tbuilds {b}, a binary the ebuild installs")
                return 0
    print(f"{listed[0]}\tfirst listed member (none matches PN {pn} or an installed binary)")
    return 0


def main(argv: list[str]) -> int:
    if len(argv) >= 2 and argv[0] == "names":
        for n in names(load(argv[1])):
            print(n)
        return 0
    if len(argv) >= 3 and argv[0] == "member":
        return member(argv[1], argv[2], argv[3:])
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except (OSError, tomllib.TOMLDecodeError) as err:
        print(f"cargo_pick: {err}", file=sys.stderr)
        sys.exit(1)
