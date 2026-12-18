#!/bin/sh
# Runs the hooks end to end with a fake `claude` that prints a messy name.
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin" "$tmp/data"
cat >"$tmp/bin/claude" <<'FAKE'
#!/bin/sh
cat >"$FAKE_SEEN"
printf '{"type":"result","result":"\\n\\"Fix the login bug in auth.ts.\\"\\nextra line","usage":{"input_tokens":5,"cache_creation_input_tokens":10,"cache_read_input_tokens":20,"output_tokens":7},"total_cost_usd":0.0012,"is_error":false}\n'
FAKE
chmod +x "$tmp/bin/claude"
export PATH="$tmp/bin:$PATH" FAKE_SEEN="$tmp/seen" CLAUDE_RENAME_EVERY=2
unset CLAUDE_RENAME_CHILD CLAUDE_CODE_ENTRYPOINT 2>/dev/null || true
cat >"$tmp/t.jsonl" <<'T'
{"type":"user","message":{"content":"Fix the login bug"}}
{"type":"assistant","message":{"content":[{"type":"thinking","thinking":"secret"}]}}
{"type":"assistant","message":{"content":[{"type":"text","text":"Found it"}]}}
{"type":"user","message":{"content":"<task-notification>\n<task-id>b42</task-id>\nnoise</task-notification>"}}
T
run() { sh "$here/scripts/rename.sh" "$1" "$tmp/data"; }
fail() { echo "FAIL: $*"; exit 1; }
stop_in="{\"session_id\":\"s1\",\"transcript_path\":\"$tmp/t.jsonl\"}"

echo "$stop_in" | run stop
grep -q 'Found it' "$tmp/seen" || fail "conversation not sent"
grep -q secret "$tmp/seen" && fail "thinking leaked"
grep -q noise "$tmp/seen" && fail "task notification leaked"
[ "$(cat "$tmp/data/s1.pending")" = "Fix the login bug in auth.ts" ] || fail "clean: $(cat "$tmp/data/s1.pending")"
[ "$(tail -n 1 "$tmp/t.jsonl")" = '{"type":"custom-title","customTitle":"Fix the login bug in auth.ts","sessionId":"s1"}' ] || fail "transcript row: $(tail -n 1 "$tmp/t.jsonl")"

out=$(echo '{"session_id":"s1","prompt":"x \"session_id\":\"evil\""}' | run prompt)
[ "$out" = '{"hookSpecificOutput":{"hookEventName":"UserPromptSubmit","sessionTitle":"Fix the login bug in auth.ts"}}' ] || fail "prompt: $out"
[ -z "$(echo '{"session_id":"s1"}' | run prompt)" ] || fail "pending not consumed"

# Turn 2 renames (every 2), turn 3 does not.
rm "$tmp/seen"; echo "$stop_in" | run stop; [ -f "$tmp/seen" ] || fail "turn 2 skipped"
rm "$tmp/seen"; echo "$stop_in" | run stop; [ -f "$tmp/seen" ] && fail "turn 3 renamed"

# A name already there when we first look (older, or carried over by /clear)
# is replaced.
echo "{\"session_id\":\"s2\",\"transcript_path\":\"$tmp/t.jsonl\"}" | run stop
out=$(echo '{"session_id":"s2","session_title":"Old name from before"}' | run prompt)
case $out in *'"sessionTitle":"Fix the login bug in auth.ts"'*) ;; *) fail "existing name not replaced: $out" ;; esac

# Our own name coming back is not a rename by you.
echo "{\"session_id\":\"s2\",\"transcript_path\":\"$tmp/t.jsonl\"}" | run stop
echo '{"session_id":"s2","session_title":"Fix the login bug in auth.ts"}' | run prompt >/dev/null
[ -f "$tmp/data/s2.manual" ] && fail "own name taken for yours"

# You rename it mid-session: hands off from then on.
echo '{"session_id":"s3"}' | run prompt >/dev/null
echo "{\"session_id\":\"s3\",\"transcript_path\":\"$tmp/t.jsonl\"}" | run stop
out=$(echo '{"session_id":"s3","session_title":"My own name"}' | run prompt)
[ -z "$out" ] && [ -f "$tmp/data/s3.manual" ] || fail "manual name overwritten: $out"

# Long names are cut on a word.
printf '#!/bin/sh\ncat >/dev/null; echo '"'"'{"is_error":false,"result":"%s"}'"'"'\n' "$(printf 'word %.0s' $(seq 30))" >"$tmp/bin/claude"
echo "{\"session_id\":\"s4\",\"transcript_path\":\"$tmp/t.jsonl\"}" | run stop
t=$(cat "$tmp/data/s4.pending"); [ ${#t} -le 60 ] && [ "${t% }" = "$t" ] || fail "long: '$t'"

# Headless `claude -p` runs are left alone.
echo "{\"session_id\":\"s5\",\"transcript_path\":\"$tmp/t.jsonl\"}" | CLAUDE_CODE_ENTRYPOINT=sdk-cli run stop
[ -f "$tmp/data/s5.turns" ] && fail "headless run counted"

# An API error is never a name.
printf '#!/bin/sh\ncat >/dev/null; echo '"'"'{"is_error":true,"result":"API Error: overloaded"}'"'"'\n' >"$tmp/bin/claude"
echo "{\"session_id\":\"s6\",\"transcript_path\":\"$tmp/t.jsonl\"}" | run stop
[ -f "$tmp/data/s6.pending" ] && fail "error became a name: $(cat "$tmp/data/s6.pending")"

# The log has one line per rename, with usage.
grep -q "	1	.*	5+10+20	7	0.0012	.*	Fix the login bug in auth.ts\$" "$tmp/data/log" || fail "log: $(head -n 1 "$tmp/data/log")"

echo ok
