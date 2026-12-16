#!/usr/bin/env bash
# A packaged install inside a HOME that is a git repository installs, instead of being refused as a branch.
#
# WHY THIS EXISTS. npx unpacks the package under ~/.npm/_npx/…, pipx under a site-packages in HOME. When
# HOME is a git repository (dotfiles), `git rev-parse` succeeds from there, and the rollout guard judged the
# dotfiles repository's branch: "kijito-tools is checked out on 'master', not main", exit 3, nothing
# installed, although the README says a packaged install needs no flag. --from-main would even have fetched
# the dotfiles repo's origin (eval 2026-12-16, docs vs code).
#
# What must hold, each driving the REAL install.sh from a copy laid out the way each runner lays it out:
#   - npx layout (…/node_modules/kijito-tools/install.sh) inside a git HOME on 'master' -> installs (0);
#   - pipx layout (…/site-packages/kijito_tools/_assets/install.sh) inside the same HOME -> installs (0);
#   - --from-main from such a copy -> refused as a packaged install (3), never a fetch of the HOME repo;
#   - control: a real kijito-tools checkout on a feature branch is still refused (3) without a flag.
#
#   bash tests/install_git_home_test.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
pass=0; fail=0
red() { printf "  FAIL  %s\n" "$1"; fail=$((fail+1)); }
grn() { printf "  ok    %s\n" "$1"; pass=$((pass+1)); }
command -v git >/dev/null 2>&1 || { echo "SKIP: git not installed"; exit 0; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed"; exit 0; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT INT TERM
H="$T/home"; mkdir -p "$H/proj"
# A HOME kept in git, on 'master', with a commit and no remote.
( cd "$H" && git init -q && git symbolic-ref HEAD refs/heads/master && git config user.email t@t && git config user.name t \
  && printf 'dotfiles\n' > .dotfiles && git add .dotfiles && git commit -qm dotfiles ) || { red "fixture: git HOME"; exit 1; }
[ "$(git -C "$H" rev-parse --abbrev-ref HEAD)" = master ] && grn "fixture: HOME is a git repository on 'master'" || red "fixture: branch"

pkg() {  # $1 = directory that becomes the package root (install.sh + providers/), as the runner unpacks it
  mkdir -p "$1"; cp "$REPO/install.sh" "$1/"; cp -R "$REPO/providers" "$1/"
}
run() {  # $1 = package root, rest = args; from a project inside HOME; prints output then rc=N
  local root="$1"; shift
  (cd "$H/proj" && env -u TMUX -u TMUX_PANE -u CLAUDE_CONFIG_DIR -u GIT_DIR -u GIT_WORK_TREE HOME="$H" \
     PATH="/usr/bin:/bin:${PATH}" KIJITO_TOOLS_FETCH_TIMEOUT=3 bash "$root/install.sh" "$@" 2>&1; echo "rc=$?")
}

NPX="$H/.npm/_npx/0a1b2c3d/node_modules/kijito-tools"; pkg "$NPX"
git -C "$NPX" rev-parse --git-dir >/dev/null 2>&1 && grn "fixture: git sees the npx copy as inside the HOME repository" || red "fixture: npx copy not inside the repo"
out=$(run "$NPX"); rc=${out##*rc=}
[ "$rc" = 0 ] && [ -f "$H/.claude/settings.json" ] && [ -x "$H/.claude/self-clear.sh" ] \
  && grn "npx layout inside a git HOME: installed (exit 0)" || red "npx layout: rc=$rc $(grep -E 'ERROR|checked out' <<<"$out")"
grep -q "checked out on 'master'" <<<"$out" && red "it still judged the HOME repository's branch" || grn "it did not judge the HOME repository's branch"

rm -rf "$H/.claude"
PIPX="$H/.local/pipx/venvs/kijito-tools/lib/python3.12/site-packages/kijito_tools/_assets"; pkg "$PIPX"
out=$(run "$PIPX"); rc=${out##*rc=}
[ "$rc" = 0 ] && [ -x "$H/.claude/self-clear.sh" ] && grn "pipx layout inside a git HOME: installed (exit 0)" || red "pipx layout: rc=$rc $(grep -E 'ERROR|checked out' <<<"$out")"

out=$(run "$NPX" --from-main); rc=${out##*rc=}
[ "$rc" = 3 ] && grep -q 'packaged install' <<<"$out" && ! grep -q 'could not fetch' <<<"$out" \
  && grn "--from-main from a packaged copy: refused as a packaged install (3), no fetch of the HOME repository" \
  || red "--from-main from a packaged copy: rc=$rc $out"

# Control: the guard still guards a real checkout. A kijito-tools clone on a feature branch, outside HOME.
CO="$T/checkout"; pkg "$CO"
( cd "$CO" && git init -q && git symbolic-ref HEAD refs/heads/main && git config user.email t@t && git config user.name t \
  && git add -A && git commit -qm main && git checkout -qb feature && printf 'x\n' > FEATURE && git add FEATURE \
  && git commit -qm feature ) || red "fixture: checkout"   # a commit of its own: at main's commit it would count as main
out=$(run "$CO"); rc=${out##*rc=}
[ "$rc" = 3 ] && grep -q "checked out on 'feature', not main" <<<"$out" \
  && grn "control: a real checkout on a feature branch is still refused (3)" || red "control: rc=$rc $out"
out=$(run "$CO" --allow-branch); rc=${out##*rc=}
[ "$rc" = 0 ] && grn "control: and --allow-branch still installs it" || red "control --allow-branch: rc=$rc"
mkdir -p "$CO/sub"; out=$( (cd "$H/proj" && env HOME="$H" PATH="/usr/bin:/bin:${PATH}" bash -c "cd '$CO/sub' && bash ../install.sh" 2>&1); echo "rc=$?")
rc=${out##*rc=}
[ "$rc" = 3 ] && grn "control: run from a subdirectory of the checkout, the guard still applies" || red "control from a subdirectory: rc=$rc"

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
