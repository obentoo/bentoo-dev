"""Print the SRC_URI fetch map of one or more ebuilds: `<distfile> <uri>` lines.

Usage: PORTAGE_CONFIGROOT=<private root> python3 -I fetchmap.py [--names] <ebuild>...

--names prints each distfile name once and no URI. It is the only way to see a
file the user must download by hand (SRC_URI="Foo.zip"), which has no URI.

Every USE conditional is taken (useflags=None), `->` renames are resolved by
Portage, and `mirror://NAME/path` is expanded to the first three mirrors of
NAME from the thirdpartymirrors of the configured repositories. Run it with
the private config root of scripts/lib/portage-root.sh so the ebuild's repo is
its checkout.
"""

import os
import sys


def main(argv: list[str]) -> int:
    import portage  # imported late: PORTAGE_CONFIGROOT must be set first

    portdb = portage.db[portage.root]["porttree"].dbapi
    mirrors = portdb.settings.thirdpartymirrors()
    names_only = argv[:1] == ["--names"]
    status = 0
    for ebuild in argv[names_only:]:
        path = os.path.realpath(ebuild)
        pkgdir = os.path.dirname(path)
        tree = os.path.dirname(os.path.dirname(pkgdir))
        cpv = "%s/%s" % (
            os.path.basename(os.path.dirname(pkgdir)),
            os.path.basename(path)[: -len(".ebuild")],
        )
        try:
            fmap = portdb.getFetchMap(cpv, useflags=None, mytree=tree)
        except Exception as err:  # noqa: BLE001 - report and continue
            print("fetchmap: %s: %s" % (cpv, err), file=sys.stderr)
            status = 1
            continue
        for name in sorted(fmap):
            if names_only:
                print(name)
                continue
            for uri in sorted(fmap[name]):
                if uri.startswith("mirror://"):
                    mname, _, rest = uri[len("mirror://"):].partition("/")
                    for base in list(mirrors.get(mname, ()))[:3]:
                        print("%s %s/%s" % (name, base.rstrip("/"), rest))
                else:
                    print("%s %s" % (name, uri))
    return status


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
