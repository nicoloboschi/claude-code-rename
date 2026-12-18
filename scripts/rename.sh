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
    awk '{ if (length($0) > 60) { $0 = substr($0, 1, 60); sub(/[[:space:]][^[:space:]]*$/, "") } print }'
}

stop() {
  tp=$(field transcript_path)
  [ -f "$tp" ] || exit 0
  [ -f "$state.manual" ] && exit 0
  n=$(cat "$state.turns" 2>/dev/null)
  case $n in '' | *[!0-9]*) n=0 ;; esac
  n=$((n + 1))
  echo "$n" >"$state.turns"
  # A new session: sweep state left by sessions untouched for 30 days.
  [ "$n" -eq 1 ] && find "$dir" -type f ! -name owned -mtime +30 -exec rm -f {} + 2>/dev/null
  [ "$n" -eq 1 ] || [ $((n % every)) -eq 0 ] || exit 0

  # The newest conversation rows: what you said and what it said, without
  # tool calls, tool output, thinking or side conversations.
  convo=$(tail -c 4000000 "$tp" | grep -E '"type":"(user|assistant)"' |
    grep -v -e '"isSidechain":true' -e '"isMeta":true' -e '"tool_result"' \
      -e '"type":"tool_use"' -e '"type":"thinking"' |
    tail -n 30 | cut -c 1-1500)
  [ -n "$convo" ] || exit 0

  current=$(cat "$state.last" 2>/dev/null)
  keep=
  [ -n "$current" ] && keep="Current name: \"$current\". Keep it unless the work has clearly moved on."
  out=$(
    printf '%s\n' \
      'Name this coding session in 3 to 6 words, Sentence case, no quotes, no trailing period.' \
      'Say what is being worked on, as specifically as the conversation allows.' \
      "$keep" \
      'Reply with the name only. The conversation is the newest lines of its transcript (JSON).' \
      '<transcript>' "$convo" '</transcript>' |
      CLAUDE_RENAME_CHILD=1 claude -p --model "$model" --no-session-persistence \
        --setting-sources '' --strict-mcp-config --disable-slash-commands --tools '' 2>/dev/null
  ) || exit 0
  title=$(printf '%s\n' "$out" | clean)
  [ -n "$title" ] && printf '%s\n' "$title" >"$state.pending"
}

prompt() {
  named=$(field session_title)
  last=$(cat "$state.last" 2>/dev/null)
  # A name we didn't give (owned = every name this plugin gave, across sessions,
  # since /clear carries the old one over): yours. Hands off for good.
  if [ -n "$named" ] && [ "$named" != "$last" ] && ! grep -Fxq -- "$named" "$dir/owned" 2>/dev/null; then
    : >"$state.manual"
  fi
  [ -f "$state.pending" ] || exit 0
  title=$(cat "$state.pending")
  rm -f "$state.pending"
  [ -f "$state.manual" ] && exit 0
  if [ -z "$title" ] || [ "$title" = "$named" ]; then exit 0; fi
  { cat "$dir/owned" 2>/dev/null; printf '%s\n' "$title"; } | tail -n 500 >"$dir/owned.tmp" && mv "$dir/owned.tmp" "$dir/owned"
  printf '%s\n' "$title" >"$state.last"
  printf '{"hookSpecificOutput":{"hookEventName":"UserPromptSubmit","sessionTitle":"%s"}}\n' "$title"
}

case $cmd in
  stop) stop ;;
  prompt) prompt ;;
esac
exit 0
