#!/usr/bin/env bash
# The README npm and PyPI show must be the repo's README: the check exists, it can fail, and it is wired in.
#
# WHY THIS EXISTS. The package pages show the README packed at publish time, and nothing compared it with
# the repo's: npm and PyPI kijito-tools 0.2.25 show a README older than the repository's (it lacks the
# plugin section added after that release). scripts/check-readme-parity.py compares a built npm tarball,
# wheel and sdist with README.md (and, with --published, what the registries serve for a version). CI runs
# it on the built payloads; the publish workflows run it before publishing and on the published release.
#
# Fixtures only (no network, no build): this proves the checker passes on equal READMEs and FAILS on a
# changed or missing one, in each artifact type, and that the workflows call it.
#
#   bash tests/readme_parity_test.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CHK="$REPO/scripts/check-readme-parity.py"
pass=0; fail=0
red() { printf "  FAIL  %s\n" "$1"; fail=$((fail+1)); }
grn() { printf "  ok    %s\n" "$1"; pass=$((pass+1)); }
command -v python3 >/dev/null 2>&1 || { echo "FAIL: python3 is required"; exit 1; }
[ -f "$CHK" ] || { red "scripts/check-readme-parity.py is missing: nothing compares the packaged README with the repo's"; echo; echo "passed: $pass   failed: $fail"; exit 1; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT INT TERM
printf '# pkg\n\nThe real README.\n' > "$T/README.md"
# build <name> <npm-readme> <metadata-readme> <sdist-readme>; "-" leaves that README out
build() {
  python3 - "$T/$1" "$2" "$3" "$4" <<'PY'
import io, os, sys, tarfile, zipfile
out, npm, meta, sd = sys.argv[1:5]
os.makedirs(out, exist_ok=True)
def add(tf, name, data):
    ti = tarfile.TarInfo(name); ti.size = len(data); tf.addfile(ti, io.BytesIO(data))
with tarfile.open(os.path.join(out, "pkg-1.0.0.tgz"), "w:gz") as tf:
    add(tf, "package/package.json", b"{}")
    if npm != "-": add(tf, "package/README.md", open(npm, "rb").read())
header = b"Metadata-Version: 2.4\nName: pkg\nVersion: 1.0.0\nDescription-Content-Type: text/markdown\n\n"
body = open(meta, "rb").read() if meta != "-" else b""
with zipfile.ZipFile(os.path.join(out, "pkg-1.0.0-py3-none-any.whl"), "w") as zf:
    zf.writestr("pkg-1.0.0.dist-info/METADATA", header + body)
with tarfile.open(os.path.join(out, "pkg-1.0.0.tar.gz"), "w:gz") as tf:
    add(tf, "pkg-1.0.0/PKG-INFO", header + body)
    if sd != "-": add(tf, "pkg-1.0.0/README.md", open(sd, "rb").read())
PY
}
check() { python3 "$CHK" --readme "$T/README.md" --packages "$T/$1/pkg-1.0.0.tgz" "$T/$1/pkg-1.0.0-py3-none-any.whl" "$T/$1/pkg-1.0.0.tar.gz" 2>&1; }
printf '# pkg\n\nAn OLDER README.\n' > "$T/old.md"

echo "the checker:"
build same "$T/README.md" "$T/README.md" "$T/README.md"
out=$(check same); rc=$?
[ "$rc" = 0 ] && grep -q '4 checked, 0 differ' <<<"$out" && grn "equal READMEs in npm, wheel and sdist pass (4 checked)" || red "equal READMEs: rc=$rc $out"
build npmold "$T/old.md" "$T/README.md" "$T/README.md"
out=$(check npmold); rc=$?
[ "$rc" = 1 ] && grep -q 'FAIL  pkg-1.0.0.tgz package/README.md differs' <<<"$out" && grn "an older README in the npm tarball fails, naming it" || red "npm drift: rc=$rc $out"
build metaold "$T/README.md" "$T/old.md" "$T/README.md"
out=$(check metaold); rc=$?
[ "$rc" = 1 ] && grep -q 'METADATA description differs' <<<"$out" && grep -q 'PKG-INFO description differs' <<<"$out" \
  && grn "an older README in the wheel / sdist metadata fails" || red "metadata drift: rc=$rc $out"
build nonpm - "$T/README.md" "$T/README.md"
out=$(check nonpm); rc=$?
[ "$rc" = 1 ] && grep -q 'no README in it' <<<"$out" && grn "a tarball with no README fails" || red "missing README: rc=$rc $out"
out=$(python3 "$CHK" --packages 2>&1); rc=$?
[ "$rc" = 2 ] && grn "no artifacts named: usage error (exit 2), not a pass" || red "empty --packages: rc=$rc"

echo "wired in where it matters:"
grep -q 'check-readme-parity.py --packages "$TGZ" dist/\*.whl dist/\*.tar.gz' "$REPO/.github/workflows/test.yml" \
  && grn "CI checks the built npm, wheel and sdist payloads" || red "test.yml does not run the check on the built payloads"
grep -q 'check-readme-parity.py --packages kijito-tools-\*.tgz' "$REPO/.github/workflows/publish-npm.yml" \
  && grep -q 'check-readme-parity.py --published .* --only npm' "$REPO/.github/workflows/publish-npm.yml" \
  && grn "publish-npm checks the packed README before publishing and the published one after" || red "publish-npm.yml is not wired"
grep -q 'check-readme-parity.py --packages dist/\*.whl dist/\*.tar.gz' "$REPO/.github/workflows/publish-pypi.yml" \
  && grep -q 'check-readme-parity.py --published .* --only pypi' "$REPO/.github/workflows/publish-pypi.yml" \
  && grn "publish-pypi checks the built README before publishing and the published one after" || red "publish-pypi.yml is not wired"
awk '/npm publish/{p=NR} /--packages kijito-tools/{c=NR} END{exit !(c && p && c < p)}' "$REPO/.github/workflows/publish-npm.yml" \
  && grn "in publish-npm the check runs BEFORE npm publish" || red "publish-npm: the check does not precede the publish"

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
