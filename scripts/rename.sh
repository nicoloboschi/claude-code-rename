#!/bin/sh
# auto-rename: every few turns, name the session after what it is about.
#
#   rename.sh stop   <dataDir>   Stop hook (async): count the turn; on the first
#                                and every Nth, ask Haiku for a name and leave it
#                                in <sid>.pending.
#   rename.sh prompt <dataDir>   UserPromptSubmit hook: hand the waiting name to
#                                Claude Code as `sessionTitle`, the same as /rename.
#
# A name you give by hand (/rename, --name) is never overwritten: the session is
# left alone from then on. Plain POSIX sh, no dependencies beyond `claude`.
# Every path exits 0, so a failure never blocks a turn.

cmd=$1
dir=$2
case $dir in '' | *'${'*) dir="$HOME/.claude/auto-rename" ;; esac
# The Haiku call is itself a Claude Code; it must never name anything.
[ -n "$CLAUDE_RENAME_CHILD" ] && exit 0
# `claude -p` (scripts, scheduled jobs): one turn, no next prompt to carry a
# name, nobody looking at it. Naming those was most of the cost.
[ "$CLAUDE_CODE_ENTRYPOINT" = sdk-cli ] && exit 0
mkdir -p "$dir" 2>/dev/null || exit 0

every=${CLAUDE_RENAME_EVERY:-5}
case $every in '' | *[!0-9]* | 0) every=5 ;; esac
model=${CLAUDE_RENAME_MODEL:-haiku}

input=$(cat)

# First value of a string field in the hook's JSON input. Keys come before the
# prompt text, so the first match is the real one.
field() {
  printf '%s' "$input" | tr '\n' ' ' |
    grep -o "\"$1\"[[:space:]]*:[[:space:]]*\"[^\"]*\"" | head -n 1 |
    sed 's/^[^:]*:[[:space:]]*"//; s/"$//; s/\\\\/\\/g'
}

sid=$(field session_id)
case $sid in '' | *[!A-Za-z0-9_-]*) exit 0 ;; esac
state="$dir/$sid"

# The model's reply made into a name: first non-empty line, no quotes,
# backslashes or control characters, at most 60 characters.
clean() {
  sed '/^[[:space:]]*$/d' | head -n 1 | tr -d '\000-\037"\\`*#' |
    sed 's/^[[:space:]]*//; s/^[Tt]itle:[[:space:]]*//; s/^[Nn]ame:[[:space:]]*//' |
    sed "s/^'*//; s/'*\$//; s/[.[:space:]]*\$//" |
    awk '{ if (NF > 6) { s = $1; for (i = 2; i <= 6; i++) s = s " " $i; $0 = s }
           if (length($0) > 60) { $0 = substr($0, 1, 60); sub(/[[:space:]][^[:space:]]*$/, "") } print }'
}

stop() {
  tp=$(field transcript_path)
  [ -f "$tp" ] || exit 0
  [ -f "$state.manual" ] && exit 0
  n=$(cat "$state.turns" 2>/dev/null)
  case $n in '' | *[!0-9]*) n=0 ;; esac
  n=$((n + 1))
  echo "$n" >"$state.turns"
  # A new session: sweep state left by sessions untouched for 30 days, and keep
  # the log to its newest 1000 lines.
  if [ "$n" -eq 1 ]; then
    find "$dir" -type f ! -name log -mtime +30 -exec rm -f {} + 2>/dev/null
    if [ -f "$dir/log" ] && [ "$(wc -l <"$dir/log")" -gt 1000 ]; then
      tail -n 1000 "$dir/log" >"$dir/log.$$" && mv "$dir/log.$$" "$dir/log"
    fi
  fi
  [ "$n" -eq 1 ] || [ $((n % every)) -eq 0 ] || exit 0

  # Conversation rows as plain text: what you said and what it said, without
  # tool calls, tool output, thinking or side conversations. Only the text goes
  # to the model, one "User:"/"Claude:" line per message; the rows' ids, paths
  # and timestamps were most of the tokens.
  rows() {
    grep -E '"type":"(user|assistant)"' |
      grep -v -e '"isSidechain":true' -e '"isMeta":true' -e '"tool_result"' \
        -e '"type":"tool_use"' -e '"type":"thinking"' \
        -e '"content":"<task-notification>' -e '"content":"<local-command' |
      awk -v max="$1" '{
        who = ($0 ~ /"type":"assistant"/) ? "Claude" : "User"
        s = $0; text = ""
        while (match(s, /"(text|content)":"([^"\\]|\\.)*"/)) {
          t = substr(s, RSTART, RLENGTH); s = substr(s, RSTART + RLENGTH)
          sub(/^"(text|content)":"/, "", t); sub(/"$/, "", t)
          text = text " " t
        }
        gsub(/\\n|\\t/, " ", text); gsub(/<[a-z-]+>[^<]*<\/[a-z-]+>/, " ", text)
        gsub(/\\"/, "\"", text); gsub(/  +/, " ", text); sub(/^ +/, "", text)
        if (text != "") print who ": " substr(text, 1, max)
      }'
  }
  # How the session began (its first requests: what it is about) and where it
  # is now. Seeing only the newest turns made the name chase each subtask.
  first=$(head -c 2000000 "$tp" | rows 300 | grep '^User: ' | head -n 3)
  convo=$(tail -c 4000000 "$tp" | rows 400 | tail -n 20)
  [ -n "$convo" ] || exit 0

  current=$(cat "$state.last" 2>/dev/null)
  keep=
  [ -n "$current" ] && keep="Current name: \"$current\". Reply with it unchanged if it still fits the session as a whole; change it only if the main subject is now different."
  started=$(date +%s)
  out=$(
    printf '%s\n' \
      '<start>' "$first" '</start>' \
      '<latest>' "$convo" '</latest>' \
      'Above: how a coding session started, and its newest messages. Name the session after its main subject: the thing the whole session is about, not the latest small step.' \
      'Rules: 2 to 5 words. A noun phrase in Sentence case, like a document title. Name the specific thing (feature, bug, file, PR), not the activity. One subject only: never "and" or "&". No colon, no quotes, no trailing period.' \
      'Good: "OAuth token refresh race", "Invoice PDF export", "PR 4011 e2e tests". Bad: "Fixing bugs and shipping PRs", "Session naming: rename freeze fix", "Keyword research and scoreboard job".' \
      "$keep" \
      'Reply with the name only.' |
      # Run from our own folder with CLAUDE.md, memory and git notes off: in a
      # project with a big CLAUDE.md that was 12k tokens a rename. (Haiku still
      # thinks on longer prompts whatever the settings say: ~200 tokens.)
      (cd "$dir" && CLAUDE_RENAME_CHILD=1 CLAUDE_CODE_DISABLE_CLAUDE_MDS=1 CLAUDE_CODE_DISABLE_AUTO_MEMORY=1 \
        CLAUDE_CODE_DISABLE_GIT_INSTRUCTIONS=1 CLAUDE_CODE_DISABLE_THINKING=1 MAX_THINKING_TOKENS=0 claude -p --model "$model" --no-session-persistence \
        --setting-sources '' --strict-mcp-config --disable-slash-commands --tools '' \
        --output-format json 2>/dev/null)
  ) || exit 0
  # A failed call still answers, with the error as its "result": never a name.
  case $out in *'"is_error":false'*) ;; *) exit 0 ;; esac
  num() { printf '%s' "$out" | grep -o "\"$1\":[0-9.e-]*" | head -n 1 | cut -d: -f2; }
  title=$(printf '%s' "$out" | grep -oE '"result":"([^"\\]|\\.)*"' | head -n 1 |
    sed 's/^"result":"//; s/"$//; s/\\n/\n/g' | clean)
  if [ -n "$title" ] && [ "$title" != "$current" ]; then
    printf '%s\n' "$title" >"$state.pending"
    # Claude Code only takes a hook's name on your next prompt. Until then, a
    # name row at the end of the transcript (the same row /rename writes) shows
    # the new name to anything reading it: /resume, terminal apps. One short
    # append, atomic. CLAUDE_RENAME_WRITE_TRANSCRIPT=0 turns it off.
    [ "${CLAUDE_RENAME_WRITE_TRANSCRIPT:-1}" = 0 ] ||
      printf '{"type":"custom-title","customTitle":"%s","sessionId":"%s"}\n' "$title" "$sid" >>"$tp"
  fi
  # One line per rename (appended, so sessions ending together don't clash):
  # when, session, turn, seconds, bytes sent, input tokens (fresh + cache
  # write + cache read), output tokens, cost in USD, transcript, the name.
  printf '%s\t%s\t%s\t%s\t%s\t%s+%s+%s\t%s\t%s\t%s\t%s\n' "$(date '+%F %T')" "$sid" "$n" \
    $(($(date +%s) - started)) ${#convo} "$(num input_tokens)" "$(num cache_creation_input_tokens)" \
    "$(num cache_read_input_tokens)" "$(num output_tokens)" "$(num total_cost_usd)" "$tp" "$title" >>"$dir/log"
}

prompt() {
  named=$(field session_title)
  last=$(cat "$state.last" 2>/dev/null)
  # The name changed since the last prompt, and not to one we gave: you renamed
  # it (/rename, or an app doing it for you). Hands off for good. A name already
  # there when we first look (an older one, or one /clear carried over) is not
  # a rename, and gets replaced.
  if [ -f "$state.seen" ] && [ "$named" != "$(cat "$state.seen")" ] && [ "$named" != "$last" ]; then
    : >"$state.manual"
  fi
  printf '%s\n' "$named" >"$state.seen"
  [ -f "$state.pending" ] || exit 0
  title=$(cat "$state.pending")
  rm -f "$state.pending"
  [ -f "$state.manual" ] && exit 0
  if [ -z "$title" ] || [ "$title" = "$named" ]; then exit 0; fi
  printf '%s\n' "$title" >"$state.last"
  printf '{"hookSpecificOutput":{"hookEventName":"UserPromptSubmit","sessionTitle":"%s"}}\n' "$title"
}

case $cmd in
  stop) stop ;;
  prompt) prompt ;;
esac
exit 0
