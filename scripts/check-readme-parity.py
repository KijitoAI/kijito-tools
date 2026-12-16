#!/usr/bin/env python3
"""The README a package page shows must be the repo's README: npm, the wheel and the sdist all carry one.

WHY. npm and PyPI show the README that was packed at publish time, and nothing compared it with the
repo's. A README fixed after a release stays wrong on both package pages until the next publish, and a
packaging step that picks up the wrong file would go unseen. This makes the comparison a check.

  check-readme-parity.py [--readme README.md] --packages <file> [<file> ...]
      Built artifacts: an npm tarball (*.tgz: package/README.md), a wheel (*.whl: the METADATA body)
      or an sdist (*.tar.gz: PKG-INFO body and the README.md it ships). Exit 0 when every one carries
      the README byte for byte, 1 when any differs or has none, 2 on bad usage.
  check-readme-parity.py [--readme README.md] --published <version> [--only npm|pypi] [--package kijito-tools]
                         [--wait <seconds>]
      The released artifacts on the registries (read-only GETs): the npm tarball of that version and
      PyPI's description of it. Run at the release tag, after publishing, so README.md is the tag's.
      --only limits it to one registry (each publish workflow checks the one it published to).
      A registry can take minutes to serve a version it has accepted, so each fetch keeps trying for
      --wait seconds (default 600) before it fails.

The metadata body is compared after removing trailing newlines on both sides (the metadata format
does not keep them); everything else must match exactly.
"""
import io
import json
import sys
import tarfile
import time
import urllib.request
import zipfile
from email.parser import BytesHeaderParser

UA = "kijito-tools-readme-parity"


def metadata_body(raw):
    """The description in a METADATA / PKG-INFO file: everything after the header block."""
    BytesHeaderParser().parsebytes(raw)  # raises on a file that is not metadata at all
    sep = raw.find(b"\n\n")
    return raw[sep + 2:] if sep >= 0 else b""


def readme_from_npm_tgz(data):
    with tarfile.open(fileobj=io.BytesIO(data), mode="r:gz") as tf:
        for m in tf.getmembers():
            if m.name == "package/README.md":
                return tf.extractfile(m).read()
    return None


def readmes_from_artifact(path):
    """[(label, bytes or None, is_metadata)] for one built artifact."""
    with open(path, "rb") as fh:
        data = fh.read()
    name = path.rsplit("/", 1)[-1]
    if name.endswith(".whl"):
        with zipfile.ZipFile(io.BytesIO(data)) as zf:
            meta = [n for n in zf.namelist() if n.endswith(".dist-info/METADATA")]
            body = metadata_body(zf.read(meta[0])) if len(meta) == 1 else None
        return [(name + " METADATA description", body, True)]
    if name.endswith(".tgz"):
        return [(name + " package/README.md", readme_from_npm_tgz(data), False)]
    if name.endswith(".tar.gz"):
        out = []
        with tarfile.open(fileobj=io.BytesIO(data), mode="r:gz") as tf:
            names = tf.getnames()
            top = names[0].split("/", 1)[0] if names else ""
            pkg = top + "/PKG-INFO"
            out.append((name + " PKG-INFO description",
                        metadata_body(tf.extractfile(pkg).read()) if pkg in names else None, True))
            rd = top + "/README.md"
            out.append((name + " README.md", tf.extractfile(rd).read() if rd in names else None, False))
        return out
    raise SystemExit("unknown artifact type (want .tgz, .whl or .tar.gz): " + path)


# How long --published keeps asking a registry for a version it does not serve yet. npm accepts a publish
# before its CDN serves the tarball: for 0.2.26 and 0.2.27 the tarball 404'd for about 2.5 and 5.5 minutes
# after `npm publish` returned, so a ~2.5-minute budget turned two good releases red. --wait overrides it.
WAIT_SECONDS = 600


def get(url, wait=None):
    wait = WAIT_SECONDS if wait is None else wait
    deadline, last, i = time.monotonic() + wait, None, 0
    while True:
        try:
            req = urllib.request.Request(url, headers={"User-Agent": UA})
            with urllib.request.urlopen(req, timeout=30) as r:
                return r.read()
        except Exception as e:  # registries take a while to show a new version
            last = e
            left = deadline - time.monotonic()
            if left <= 0:
                break
            time.sleep(min(10 * (i + 1), 30, left))
            i += 1
    raise SystemExit("could not fetch %s after waiting %ds: %s" % (url, wait, last))


def readmes_published(version, package, only=None):
    out = []
    if only in (None, "npm"):
        tgz = get("https://registry.npmjs.org/%s/-/%s-%s.tgz" % (package, package, version))
        out.append(("npm %s@%s package/README.md" % (package, version), readme_from_npm_tgz(tgz), False))
    if only in (None, "pypi"):
        info = json.loads(get("https://pypi.org/pypi/%s/%s/json" % (package, version)))["info"]
        out.append(("PyPI %s %s description" % (package, version), (info.get("description") or "").encode(), True))
    return out


def first_difference(a, b):
    al, bl = a.splitlines(), b.splitlines()
    for i, (x, y) in enumerate(zip(al, bl)):
        if x != y:
            return "line %d: repo %r / package %r" % (i + 1, x[:70], y[:70])
    return "the repo README has %d lines, the package's %d" % (len(al), len(bl))


def main(argv):
    global WAIT_SECONDS
    readme, mode, rest, package, only = "README.md", None, [], "kijito-tools", None
    i = 0
    while i < len(argv):
        a = argv[i]
        if a == "--readme" and i + 1 < len(argv):
            readme = argv[i + 1]; i += 2; continue
        if a == "--package" and i + 1 < len(argv):
            package = argv[i + 1]; i += 2; continue
        if a == "--only" and i + 1 < len(argv) and argv[i + 1] in ("npm", "pypi"):
            only = argv[i + 1]; i += 2; continue
        if a == "--wait" and i + 1 < len(argv) and argv[i + 1].isdigit():
            WAIT_SECONDS = int(argv[i + 1]); i += 2; continue
        if a in ("--packages", "--published"):
            mode = a; i += 1; continue
        rest.append(a); i += 1
    if mode is None or not rest or (mode == "--published" and len(rest) != 1):
        print(__doc__, file=sys.stderr)
        return 2
    with open(readme, "rb") as fh:
        want = fh.read()
    found = []
    if mode == "--packages":
        for path in rest:
            found += readmes_from_artifact(path)
    else:
        found = readmes_published(rest[0], package, only)
    bad = 0
    for label, got, is_meta in found:
        if got is None:
            print("FAIL  %s: no README in it" % label); bad += 1; continue
        a, b = (want.rstrip(b"\n"), got.rstrip(b"\n")) if is_meta else (want, got)
        if a == b:
            print("ok    %s equals %s" % (label, readme))
        else:
            bad += 1
            print("FAIL  %s differs from %s (%s)" % (label, readme,
                  first_difference(a.decode("utf-8", "replace"), b.decode("utf-8", "replace"))))
    print("README parity: %d checked, %d differ" % (len(found), bad))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
