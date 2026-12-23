#!/usr/bin/env bash
# Do the skills DESIGNATE the current-state note as the persona's pointer, and check that it took?
#
# WHY THIS EXISTS. The post-/clear resume and both skills fail closed without ONE current-state pointer
# that kijito_startup names. Kijito designates it per persona (MCP kijito_persona(action="set_pointer",
# persona=..., memory_id=...), REST POST /api/persona/pointer), and kijito_startup then shows that memory
# in full under "## Your current state (pointer [<id>])". The skills only said "record its ID in
# your project CLAUDE.md": nothing designated the note, so a new persona's first self-clear could land in
# a session that had no pointer to resume from (eval 2026-12-16, stall 3).
#
# What must hold (the skills are prose, so the CLAUSES are checked, not the wording):
#   kijito-start Path B   creates the note, designates it with set_pointer, and verifies startup names it;
#   kijito-start Path A   handles a persona whose note exists but is not designated: designate the
#                         EXISTING note, never create a second one, then verify;
#   kijito-qa-memory      Phase 3 designates (or confirms) and verifies before Phase 4; the cold boot
#                         fails when startup shows no designated pointer;
#   both                  name the call in the engine's own shape (action/persona/memory_id) and its REST
#                         twin; the project CLAUDE.md is a secondary convenience, never the mechanism;
#   POSITION-FREE         where the section sits in the reply differs between engine versions (after the
#                         identity block today; first of all once the engine's M698 deploys), so no skill,
#                         README, CHANGELOG or snippet line may say "opens with", "first line", "shows it
#                         first" or "right after the identity block": they say to look for the heading;
#   one pointer           the designated pointer is authoritative: another pointer-looking note is not a tie
#                         (it is reported, to be faded); a faded note is refused with the engine's own advice.
#
#   bash tests/pointer_designation_test.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SK="$REPO/providers/claude/skills"
pass=0; fail=0
red() { printf "  FAIL  %s\n" "$1"; fail=$((fail+1)); }
grn() { printf "  ok    %s\n" "$1"; pass=$((pass+1)); }

# section <file> <heading-start> -> the text from that "## " heading to the next "## " heading
section() { awk -v h="$2" 'index($0, h) == 1 { on = 1; print; next } on && /^## / { exit } on { print }' "$1"; }

CALL='kijito_persona\(action="set_pointer", persona="<P>", memory_id=<[a-z ]*id>\)'
REST='POST /api/persona/pointer'
HEAD='## Your current state \(pointer \[<[a-z ]*id>\]\)'
GETP='kijito_persona\(action="get_pointer", persona="<P>"\)'
GETREST='GET /api/persona/pointer\?persona=<P>'
LIVE='Current-state pointer of "<P>": \[<[a-z ]*id>\] — live\.'
NOSESSION='without counting as a session'
FALLBACK='without `get_pointer` answers that the action is unknown'

# Every check is "this text matches these patterns (all of them)". Run once on an empty document first:
# a pattern that matches nothing-at-all can never fail, so it would bless any skill.
check() {  # label, text, patterns...
  local label="$1" text="$2" pat miss=""; shift 2
  for pat in "$@"; do grep -Eqi -- "$pat" <<<"$text" || miss="$miss [$pat]"; done
  if [ -z "$miss" ]; then grn "$label"; else red "$label — missing:$miss"; fi
}
echo "selftest: every pattern rejects an empty document"
for pat in "$CALL" "$REST" "$HEAD" "$GETP" "$GETREST" "$LIVE" "$NOSESSION" "$FALLBACK" 'never (create|write) a second' 'No current-state pointer is designated' \
           'optional convenience' 'Do not start Phase 4' 'FAIL the boot if startup says'; do
  grep -Eqi -- "$pat" /dev/null && red "VACUOUS: '$pat' matches an empty document" || grn "non-vacuous: $pat"
done

START="$SK/kijito-start/SKILL.md"; QA="$SK/kijito-qa-memory/SKILL.md"
B=$(section "$START" '## Path B'); A=$(section "$START" '## Path A')
P3=$(section "$QA" '## Phase 3'); P4=$(section "$QA" '## Phase 4')
[ -n "$B" ] && [ -n "$A" ] && [ -n "$P3" ] && [ -n "$P4" ] && grn "fixture: the four sections were found" \
  || red "fixture: a section heading moved (A=${#A} B=${#B} P3=${#P3} P4=${#P4} chars)"

echo "kijito-start, Path B (new persona):"
check "creates the note, designates it with set_pointer (MCP and REST), and verifies startup names it" "$B" \
  "Create the current-state pointer, then DESIGNATE it" "$CALL" "$REST" "$HEAD" 'run `kijito_startup\(persona="<P>"\)` again'
check "the project CLAUDE.md is only an optional convenience, skipped where the edit would wait for approval" "$B" \
  'CLAUDE\.md` is an optional convenience' 'not the mechanism' 'unattended pane'

check "Path B verifies the designation with get_pointer (MCP and REST, not a session), with the startup fallback" "$B" \
  "$GETP" "$GETREST" "$LIVE" "$NOSESSION" "$FALLBACK"

echo "kijito-start, Path A (existing persona, note not designated):"
check "recognises an undesignated persona by startup's own words, finds the EXISTING note, designates it" "$A" \
  'No current-state pointer is designated for "<P>"' 'Your likely current-state note is \[<id>\]' \
  'never create a second note while one exists' "$CALL" "$REST"
check "verifies the designation and fails closed on two candidate notes" "$A" \
  'confirm it now shows `## Your current state \(pointer \[<id>\]\)`' 'fail closed'
check "Path A verifies the designation with get_pointer (MCP and REST, not a session), with the startup fallback" "$A" \
  "$GETP" "$GETREST" "$LIVE" "$NOSESSION" "$FALLBACK"
check "names the server's refusals and the stale-tool-list case" "$A" \
  "another persona's memory" 'retired one' 'cached an old tool list'
grep -q 'record its ID (in your project `CLAUDE.md` is a good place)' "$START" \
  && red "kijito-start still makes the CLAUDE.md record the way the pointer is found" || grn "CLAUDE.md is no longer the pointer mechanism"

echo "kijito-qa-memory:"
check "Phase 3: designate (never a second note), create+designate when none exists, verify before Phase 4" "$P3" \
  'DESIGNATED, not just written' 'never write a second one' "$CALL" "$REST" \
  'CREATE one as a stable memory, then designate it' "$HEAD" 'Do not start Phase 4 until it does' 'optional convenience'
check "Phase 3 verifies the designation with get_pointer (MCP and REST, not a session), with the startup fallback" "$P3" \
  "$GETP" "$GETREST" "$LIVE" "$NOSESSION" "$FALLBACK"
check "Phase 3: kijito_update keeps the designation and kijito_correct moves it" "$P3" \
  '`kijito_update` keeps the designation' 'moves it to the correction'
check "Phase 4: the cold boot fails when startup shows no designated pointer" "$P4" \
  'FAIL the boot if startup says instead that no current-state pointer is designated' \
  "## Your current state \\(pointer \\[<id>\\]\\)"
grep -q 'CREATE one as a stable memory and record its ID' "$QA" \
  && red "kijito-qa-memory still treats recording the ID as creating the pointer" || grn "recording an ID no longer stands in for designating"

echo "the pointer's place in the reply is never assumed (engine versions differ):"
POS='opens with `## Your current state|(starts|opens) with the (section|heading)|first line of (the|its) (reply|output)|(reply|output)(.s)? first line|shows (it|that memory|the pointer) first|shows first|right after (the|your|its) identity|after the identity block'
for f in "$START" "$QA" "$REPO/README.md" "$REPO/CHANGELOG.md" "$REPO/providers/claude/CLAUDE.md.snippet"; do
  hits=$(sed -n '1,/^## 0\.2\.26/p' "$f" | grep -nEi -- "$POS")
  [ -z "$hits" ] && grn "$(basename "$(dirname "$f")")/$(basename "$f"): no position claim about the pointer section" \
    || red "$(basename "$f") still places the pointer section: $hits"
done
grep -Eqi -- "$POS" <<<'kijito_startup shows it first, in full' && grep -Eqi -- "$POS" <<<'right after the identity block' \
  && grep -Eqi -- "$POS" <<<'check the first line of the reply' && ! grep -Eqi -- "$POS" <<<'the marker (the first line is the name)' \
  && grn "control: the position pattern catches the old wording" || red "control: the position pattern is blind"
check "kijito-start says to look for the heading, not a position" "$A" 'look for the heading, not for a position'
check "kijito-qa-memory says the same, in Phase 3 and in the verifier's brief" "$P3$P4" \
  'look for the heading, not for a position' 'look for the heading, not a position'

echo "the designated pointer settles ties; a faded note is refused with the engine's advice:"
check "Phase 4: another pointer-looking note is not a tie (report it, it should be faded)" "$P4" \
  'The designated pointer is authoritative; another note that looks like a pointer is not a tie: report it \(it should be faded\)'
check "kijito-start: the designated pointer is authoritative; a tie is judged only without a designation" "$A" \
  'The designated pointer is authoritative' 'Only without a designation'
check "kijito-start: a faded note is refused with the engine's advice (raise its importance), a corrected one names the correction" "$A" \
  'for a\s+corrected note it names the correction' "for a faded one it says to designate a live\s+memory \(raise this one's importance first"

echo "the call matches the engine's API shape:"
for f in "$START" "$QA"; do
  n=$(grep -Eo 'kijito_persona\(action="set_pointer", persona="[^"]+", memory_id=[^)]+\)' "$f" | wc -l | tr -d ' ')
  r=$(grep -Eo '\{"action": "set_pointer", "persona": "[^"]+", "memory_id": [^}]+\}' "$f" | wc -l | tr -d ' ')
  [ "$n" -ge 1 ] && [ "$r" -ge 1 ] && grn "$(basename "$(dirname "$f")"): $n MCP call(s) with action/persona/memory_id, $r REST body(ies) with the same keys" \
    || red "$(basename "$(dirname "$f")"): MCP calls=$n REST bodies=$r"
done
grep -q 'designate' "$REPO/providers/claude/CLAUDE.md.snippet" && grn "the snippet says the pointer is designated" || red "the snippet does not mention designating the pointer"

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
