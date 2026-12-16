#!/usr/bin/env bash
# The PyPI launcher runs the installer in the folder the person ran it from.
#
# WHY THIS EXISTS. `pipx run kijito-tools --persona alice`, run from a project folder, should write that
# folder's .kijito_persona (README: "run the installer from that folder with --persona <name>"; the
# self-clearing guide's step 2 says the same). The PyPI launcher started install.sh with cwd set to the
# package's _assets directory, so the marker landed inside site-packages and the project had none; the
# connector check also looked at the wrong folder. The npm launcher always kept the caller's directory.
#
# Drives the real kijito_tools.cli.main from a wheel-shaped copy (kijito_tools/ with _assets/ holding
# install.sh and providers/), with a scratch HOME.
#
#   bash tests/pypi_launcher_cwd_test.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
pass=0; fail=0
red() { printf "  FAIL  %s\n" "$1"; fail=$((fail+1)); }
grn() { printf "  ok    %s\n" "$1"; pass=$((pass+1)); }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not installed"; exit 0; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed"; exit 0; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT INT TERM
SITE="$T/site"; A="$SITE/kijito_tools/_assets"; mkdir -p "$A" "$T/home" "$T/proj"
cp "$REPO/src/kijito_tools/"*.py "$SITE/kijito_tools/"
cp "$REPO/install.sh" "$A/"; cp -R "$REPO/providers" "$A/"
out=$(cd "$T/proj" && env -u TMUX -u TMUX_PANE -u CLAUDE_CONFIG_DIR HOME="$T/home" PATH="/usr/bin:/bin:${PATH}" \
      python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from kijito_tools.cli import main; sys.exit(main(sys.argv[2:]))' \
      "$SITE" --persona alice 2>&1); rc=$?
[ "$rc" = 0 ] && [ -x "$T/home/.claude/self-clear.sh" ] && grn "the wheel-shaped launcher installed (exit 0)" || red "install: rc=$rc $(tail -5 <<<"$out")"
[ "$(head -n1 "$T/proj/.kijito_persona" 2>/dev/null)" = alice ] && grn "--persona wrote the marker in the folder it was run from" \
  || red "no marker in the project folder ($(ls -A "$T/proj"))"
[ ! -e "$A/.kijito_persona" ] && grn "and none inside the package's _assets" || red "the marker landed inside the package: $A/.kijito_persona"
grep -qF "$T/proj/.kijito_persona" <<<"$out" && grn "the installer names the project folder's marker" || red "output names another marker: $(grep -n 'persona' <<<"$out" | head -2)"

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
