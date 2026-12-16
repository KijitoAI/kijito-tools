#!/usr/bin/env bash
# kijito-inbox-start.sh sends your key only to the hosted API or to the server YOU named, and only from a key file.
#
# WHY THIS EXISTS. The script reads a key file and starts a producer that sends the file's contents as a
# bearer token to the API base it was given, and keeps sending after the session ends. It took --api-base
# and --token-file from argv and checked the base only for an http(s) prefix, so one command - which a
# prompt-injected agent can write, and which a `Bash(~/.claude/kijito-inbox-start.sh *)` allow rule would
# run unprompted - sent any one-line local secret to any https host (review of kijito-tools PR #17, H1).
# The monitor's own --redeem-key refuses exactly that input; the start script now applies the same rule.
#
# What must hold, measured with a loopback listener standing in for another server, and the REAL monitor
# as the producer where a request could leave:
#   1. a base that is not the hosted one is refused unless it equals ~/.config/kijito-inbox-monitor/api_base,
#      a regular file of yours at mode 0600 - from --api-base, from $KIJITO_BASE, and from a file that is
#      not 0600; the listener receives nothing and no producer runs;
#   2. a key file anywhere but the monitor's KEY_LOCATIONS is refused - from --token-file and from
#      $KIJITOMON_TOKEN_FILE, through a ".." path and through a link - with the same two guarantees;
#   3. the hosted default with a canonical key path still starts a producer (a shimmed one: no network),
#      and a base equal to the owner-only file is accepted: the real producer reaches the listener;
#   4. the script's KEY_LOCATIONS equals the monitor's (read from its source, never imported), and the
#      comparison fails when either side drifts.
#
#   bash tests/inbox_start_trust_test.sh
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
START="$REPO/providers/claude/scripts/kijito-inbox-start.sh"
MON="$REPO/providers/monitor/kijito_inbox_monitor.py"
pass=0; fail=0
red() { printf "  FAIL  %s\n" "$1"; fail=$((fail+1)); }
grn() { printf "  ok    %s\n" "$1"; pass=$((pass+1)); }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not installed"; exit 0; }

T="$(mktemp -d)"
LPID=""
cleanup() {
  pkill -f "$T/bin" 2>/dev/null; pkill -f "$T/real" 2>/dev/null
  [ -n "$LPID" ] && kill "$LPID" 2>/dev/null
  rm -rf "$T"
}
trap cleanup EXIT INT TERM
H="$T/home"; mkdir -p "$H/.config/kijito-inbox-monitor" "$H/.config/kijito" "$H/.claude" "$T/proj" "$T/bin" "$T/real" "$T/elsewhere"

# The shimmed producer (no network): it records how it was started and writes the `armed` row.
cat > "$T/bin/kijito-inbox-monitor" <<'SHIM'
#!/usr/bin/env bash
[ "${1:-}" = --safe-persona ] && { printf '%s' "$2"; exit 0; }
echo "$*" >> "$KM_ARGS_LOG"
ev=""; p=""
while [ $# -gt 0 ]; do case "$1" in --events-file) ev=$2; shift 2 ;; --persona) p=$2; shift 2 ;; *) shift ;; esac; done
printf '{"event": "armed", "persona": "%s", "cursor": 1}\n' "$p" >> "$ev"
sleep 300 & wait
SHIM
# The REAL producer: a copy of the repo's monitor under the installed name, so its command line names
# $T/real/kijito-inbox-monitor and pgrep can find (and the cleanup can stop) it.
cp "$MON" "$T/real/kijito-inbox-monitor"
# The self-test, shimmed: the stream is proven, the consumer is left (exit 3 from the start script).
cat > "$T/bin/selftest" <<'SHIM'
#!/usr/bin/env bash
echo "  ok    stream: the message reached x after ~1s"; echo "  FAIL  consumer: nothing reads x"; exit 1
SHIM
chmod +x "$T/bin/kijito-inbox-monitor" "$T/real/kijito-inbox-monitor" "$T/bin/selftest"

# The loopback listener: logs every request with its Authorization header, and answers like an empty inbox.
cat > "$T/listener.py" <<'PY'
import http.server, json, sys
log = sys.argv[1]
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        with open(log, "a") as f:
            f.write("%s %s auth=%s\n" % (self.command, self.path, self.headers.get("Authorization")))
        body = {"result": [], "next_before_id": None} if self.path.startswith("/api/inbox") else {"result": []}
        data = json.dumps(body).encode()
        self.send_response(200); self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data))); self.end_headers(); self.wfile.write(data)
    def log_message(self, *a):
        pass
s = http.server.HTTPServer(("127.0.0.1", 0), H)
open(sys.argv[2], "w").write(str(s.server_address[1]))
s.serve_forever()
PY
: > "$T/requests"
python3 -I "$T/listener.py" "$T/requests" "$T/port" & LPID=$!
i=0; while [ ! -s "$T/port" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i+1)); done
PORT=$(cat "$T/port" 2>/dev/null)
LB="http://127.0.0.1:$PORT"
[ -n "$PORT" ] && grn "fixture: a loopback listener on $LB" || { red "fixture: the listener did not start"; exit 1; }

# Keys: a canonical one, and a one-line secret somewhere else.
printf 'kjt_CANONICALwatcherkey000000000000000000000\n' > "$H/.config/kijito-inbox-monitor/token"
printf 'kjt_CANONICALrestkey0000000000000000000000000\n' > "$H/.config/kijito/api_token"
printf 'kjt_ELSEWHEREsecret0000000000000000000000000\n' > "$T/elsewhere/key"
chmod 600 "$H/.config/kijito-inbox-monitor/token" "$H/.config/kijito/api_token" "$T/elsewhere/key"
ln -s "$T/elsewhere/key" "$H/.claude/.kijito_api_token.linked"
mkdir -p "$H/elsewhere"; printf 'kjt_TRAVERSALsecret0000000000000000000000000\n' > "$H/elsewhere/.kijito_api_token"

# run <bin dir> <persona> [args...]: the start script as installed would run, from the project dir.
# Extra environment goes in RUN_ENV (name=value words).
run() {
  local bin=$1 p=$2; shift 2
  ( cd "$T/proj" && env -i HOME="$H" PATH="$bin:/usr/bin:/bin" KIJITO_SELFTEST="$T/bin/selftest" KM_ARGS_LOG="$T/km_args" \
      ${RUN_ENV:-} bash "$START" --persona "$p" "$@" 2>&1; echo "rc=$?" )
}
producers() { pgrep -f "$1/kijito-inbox-monitor .*--persona $2( |\$)" 2>/dev/null | wc -l | tr -d ' '; }
reqs() { grep -c . "$T/requests" 2>/dev/null | tr -d ' '; }
started() { [ -f "$T/km_args" ] || { echo 0; return; }; grep -c -- "--persona $1 " "$T/km_args"; }
API_FILE="$H/.config/kijito-inbox-monitor/api_base"

echo "1. a base other than the hosted one needs the owner-only api_base file:"
# refused <label> <expected text> <bin dir> <persona> [args...]: exit 2, the text, no producer, no request.
refused() {
  local label=$1 want=$2 bin=$3 p=$4; shift 4
  local n0; n0=$(reqs)
  out=$(run "$bin" "$p" "$@"); rc=${out##*rc=}
  sleep 1
  if [ "$rc" = 2 ] && grep -qF -- "$want" <<<"$out" && grep -q 'Nothing was started and nothing was sent' <<<"$out" \
     && [ "$(producers "$bin" "$p")" = 0 ] && [ "$(started "$p")" = 0 ] && [ "$(reqs)" = "$n0" ]; then
    grn "$label: refused (2), no producer, nothing reached the listener"
  else
    red "$label: rc=$rc producers=$(producers "$bin" "$p") started=$(started "$p") requests=$(reqs) (were $n0)
$out"
    pkill -f "$bin/kijito-inbox-monitor .*--persona $p" 2>/dev/null
  fi
}
refused "--api-base https://example.invalid (no api_base file)" "does not exist" "$T/bin" p1 --api-base https://example.invalid
refused "--api-base $LB (no api_base file), real producer" "does not exist" "$T/real" p2 --api-base "$LB"
RUN_ENV="KIJITO_BASE=$LB" refused "\$KIJITO_BASE=$LB (no api_base file), real producer" "\$KIJITO_BASE names $LB" "$T/real" p3
printf '%s\n' "$LB" > "$API_FILE"; chmod 644 "$API_FILE"
refused "api_base file naming $LB at mode 0644, real producer" "is not a regular file of yours with mode 0600" "$T/real" p4
refused "api_base file at 0644 and the same --api-base, real producer" "mode 0600" "$T/real" p5 --api-base "$LB"
chmod 600 "$API_FILE"
refused "--api-base https://example.invalid with an api_base file for $LB" "allows only $LB" "$T/bin" p6 --api-base https://example.invalid
RUN_ENV="KIJITO_BASE=https://example.invalid" refused "\$KIJITO_BASE=https://example.invalid with an api_base file for $LB" "allows only $LB" "$T/bin" p7
rm -f "$API_FILE"; ln -s "$T/elsewhere/base" "$API_FILE"; printf '%s\n' "$LB" > "$T/elsewhere/base"; chmod 600 "$T/elsewhere/base"
refused "an api_base file that is a link, real producer" "mode 0600" "$T/real" p8
rm -f "$API_FILE"; printf '%s\n' "$LB" > "$API_FILE"; chmod 600 "$API_FILE"

echo "2. the key file must be one of the monitor's key files:"
refused "--token-file $T/elsewhere/key, real producer, allowed base" "is not one of the monitor's key files" "$T/real" k1 --token-file "$T/elsewhere/key"
RUN_ENV="KIJITOMON_TOKEN_FILE=$T/elsewhere/key" refused "\$KIJITOMON_TOKEN_FILE=$T/elsewhere/key, real producer" "\$KIJITOMON_TOKEN_FILE names" "$T/real" k2
refused "--token-file through '..' out of ~/.claude, real producer" "is not one of the monitor's key files" "$T/real" k3 \
  --token-file "$H/.claude/../elsewhere/.kijito_api_token"
refused "--token-file ~/.claude/.kijito_api_token.linked, a link to a secret elsewhere" "is not one of the monitor's key files" "$T/real" k4 \
  --token-file "$H/.claude/.kijito_api_token.linked"
refused "--token-file ~/.config/kijito-inbox-monitor/api_base (a monitor file, not a key file)" "is not one of the monitor's key files" "$T/real" k5 \
  --token-file "$API_FILE"
grep -q 'ELSEWHERE\|TRAVERSAL' "$T/requests" && red "a refused secret reached the listener: $(cat "$T/requests")" || grn "neither refused secret ever reached the listener"

echo "3. what must still work:"
rm -f "$API_FILE"
out=$(run "$T/bin" d1 --token-file "$H/.config/kijito/api_token"); rc=${out##*rc=}
args=$(grep -- "--persona d1 " "$T/km_args" | tail -1)
if [ "$rc" = 3 ] && grep -qF -- "--token-file $H/.config/kijito/api_token " <<<"$args" && ! grep -q -- '--api-base' <<<"$args"; then
  grn "the hosted default with --token-file ~/.config/kijito/api_token: the producer starts with that key and the default base"
else red "default base + canonical key: rc=$rc args=[$args]
$out"; fi
out=$(run "$T/bin" d2 --api-base https://api.kijito.ai/); rc=${out##*rc=}
args=$(grep -- "--persona d2 " "$T/km_args" | tail -1)
[ "$rc" = 3 ] && grep -qF -- "--api-base https://api.kijito.ai " <<<"$args" && grep -qF -- "--token-file $H/.config/kijito-inbox-monitor/token " <<<"$args" \
  && grn "--api-base https://api.kijito.ai/ (the hosted base, written out) needs no file; the default key file is found" \
  || red "explicit hosted base: rc=$rc args=[$args]
$out"
printf '%s/\n' "$LB" > "$API_FILE"; chmod 600 "$API_FILE"
n0=$(reqs)
out=$(run "$T/real" a1 --api-base "$LB"); rc=${out##*rc=}
pkill -f "$T/real/kijito-inbox-monitor .*--persona a1" 2>/dev/null
if [ "$rc" = 3 ] && grep -q 'producer armed for a1' <<<"$out" && [ "$(reqs)" -gt "$n0" ] \
   && grep -q '^GET /api/inbox.*auth=Bearer kjt_CANONICALwatcherkey' "$T/requests"; then
  grn "--api-base equal to the owner-only api_base file: the real producer arms against $LB with the canonical key"
else red "accepted base: rc=$rc requests=$(reqs) (were $n0) $(tail -3 "$T/requests")
$out"; fi
out=$(run "$T/bin" a2); rc=${out##*rc=}
args=$(grep -- "--persona a2 " "$T/km_args" | tail -1)
[ "$rc" = 3 ] && grep -qF -- "--api-base $LB " <<<"$args" && grep -qF "api   $LB (from ~/.config/kijito-inbox-monitor/api_base)" <<<"$out" \
  && grn "no flag: the owner-only file names the base on its own (trailing slash dropped)" || red "file only: rc=$rc args=[$args]
$out"
out=$(RUN_ENV="KIJITO_BASE=$LB" run "$T/bin" a3); rc=${out##*rc=}
args=$(grep -- "--persona a3 " "$T/km_args" | tail -1)
[ "$rc" = 3 ] && grep -qF -- "--api-base $LB " <<<"$args" && grn "\$KIJITO_BASE equal to the file: accepted" || red "env equal to file: rc=$rc
$out"

echo "4. the script's key locations are the monitor's:"
cat > "$T/cmp.py" <<'PY'
import ast, re, sys
mon, script = sys.argv[1], sys.argv[2]
want = None
for node in ast.parse(open(mon).read()).body:
    if isinstance(node, ast.Assign) and any(getattr(t, "id", "") == "KEY_LOCATIONS" for t in node.targets):
        want = tuple(ast.literal_eval(node.value))
m = re.search(r"^KEY_LOCATIONS=\((.*?)^\)", open(script).read(), re.S | re.M)
got = tuple(re.findall(r'"([^"]+)"', m.group(1))) if m else None
if want is None or got is None or want != got:
    print("DIFFER monitor=%r script=%r" % (want, got)); sys.exit(1)
print("SAME %d locations" % len(got))
PY
out=$(python3 -I "$T/cmp.py" "$MON" "$START"); rc=$?
[ "$rc" = 0 ] && grn "kijito-inbox-start.sh KEY_LOCATIONS == the monitor's ($out)" || red "drift: $out"
sed 's|^  ".claude/.kijito_api_token\*"$||' "$START" > "$T/start-mutant.sh"
python3 -I "$T/cmp.py" "$MON" "$T/start-mutant.sh" >/dev/null && red "the comparison passed a script missing a location" \
  || grn "control: a script missing one location is reported as drift"
python3 -I -c 'import sys; s = open(sys.argv[1]).read(); i = s.index("KEY_LOCATIONS = ("); j = s.index(")", i)
open(sys.argv[2], "w").write(s[:j] + "    \"x\",\n" + s[j:])' "$MON" "$T/mon-mutant.py"
python3 -I "$T/cmp.py" "$T/mon-mutant.py" "$START" >/dev/null && red "the comparison passed a monitor with an extra location" \
  || grn "control: a monitor with an extra location is reported as drift"

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
