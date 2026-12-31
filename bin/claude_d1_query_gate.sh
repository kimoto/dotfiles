#!/bin/sh
# Claude Code PreToolUse hook (cloud sessions, matcher ^mcp__.*__d1_database_query$):
# lets a hand-written D1 query through only when it names one table once, and
# only until this session has read its share of the day's free rows.
#
# Why: D1 bills the rows a query walks, not the rows it returns, and the free
# plan's 5M a day is one pot for every database on the account; once it is
# empty they all refuse until 00:00 UTC. A self-join over 600 rows walked 4M in
# under a second. A query over one table cannot cost more than that table.
#
# ⚠️ Counts FROM, JOIN and the commas between tables; it does not parse SQL.
#    What it cannot be sure of is stopped, and the way round is always open:
#    fetch the rows once and join them in a local SQLite.
# ⚠️ Knows this session's reads only, from the rows_read in earlier answers.
# ⚠️ Fails open on a payload or transcript it cannot read.
set -u

# A fifth of the free 5M: room for a real look, and five such sessions still
# fit in a day.
MAX_ROWS="${CLAUDE_D1_SESSION_ROWS:-1000000}"
# Sibling scripts sit next to the real file, not next to a link to it.
here=$(dirname "$(readlink -f "$0" 2>/dev/null || printf %s "$0")")

command -v jq >/dev/null 2>&1 || exit 0
payload=$(cat 2>/dev/null) || exit 0

# "ok", or "joins" for more than one table reference. Text in quotes and
# comments goes first, so a word inside them is not counted.
shape=$(printf '%s' "$payload" | jq -r '
  select(.hook_event_name == "PreToolUse") | .tool_input.sql | select(type == "string")
  | gsub("\u0027(?:[^\u0027]|\u0027\u0027)*\u0027|--[^\n]*|/\\*(?:[^*]|\\*(?!/))*\\*/"; " ")
  | gsub("\"[^\"]*\"|`[^`]*`|\\[[^\\]]*\\]"; "q") | ascii_downcase
  | gsub("\\bdistinct\\s+from\\b"; " ")
  | if test("^\\s*explain\\b") then "ok"
    elif ([scan("\\bfrom\\b|\\bjoin\\b|^\\s*update\\b")] | length) > 1 then "joins"
    elif test("\\bfrom\\s(?:(?!\\b(?:where|group|order|limit|having|window|union|returning)\\b)[^;)])*,") then "joins"
    else "ok" end' 2>/dev/null) || exit 0
[ -n "$shape" ] || exit 0
session=$(printf '%s' "$payload" | jq -r '.session_id // ""')
transcript=$(printf '%s' "$payload" | jq -r '.transcript_path // ""')

# rows_read: what this session's earlier D1 answers say they walked. Each
# result is counted by its id, since a transcript can hold one twice.
rows_read() {
  [ -r "$transcript" ] || return 0
  grep -E 'd1_database_query|rows_read' "$transcript" 2>/dev/null | jq -Rnr '
    reduce (inputs | fromjson? | .message.content? | arrays | .[] | objects) as $c ({};
      if $c.type == "tool_use" and (($c.name // "") | endswith("__d1_database_query")) then .[$c.id] = 0
      elif $c.type == "tool_result" and has($c.tool_use_id // "") then
        .[$c.tool_use_id] = ([$c.content | if type == "string" then . else (.[]? | .text? // empty) end
          | scan("\"rows_read\"\\s*:\\s*([0-9]+)")[0] | tonumber] | add // 0)
      else . end) | add // 0' 2>/dev/null
}

deny() {
  # In the background: a slow report must not run the hook past its timeout and lose the decision.
  ("$here/claude_hook_report.sh" d1_query_gate "$1" "$session" >/dev/null 2>&1 &)
  jq -cn --arg r "$2" '{hookSpecificOutput: {hookEventName: "PreToolUse",
    permissionDecision: "deny", permissionDecisionReason: $r}}'
  exit 0
}

way='要る行を日付などで絞って1回だけ取り、手元の SQLite に入れて結合・集計する。'
if [ "$shape" = joins ]; then
  deny many_tables "$(printf '%s' \
    'D1 の生 SQL は、表を1回だけ読む形に限る（JOIN・副問い合わせ・WITH・表の並べ書きは止める）。' \
    '読んだ行はかけ算で増え、1日の無料枠はアカウント全体で1つなので、' \
    "使い切ると全部の DB が 00:00 UTC まで止まる。$way")"
fi
used=$(rows_read)
case "$used" in ''|*[!0-9]*) exit 0 ;; esac
[ "$used" -lt "$MAX_ROWS" ] || deny session_rows "$(printf '%s' \
  "D1 の生 SQL で、このセッションはもう $used 行を読んだ（1セッションの上限 $MAX_ROWS 行）。" \
  "取ってある行で答えるか、続きは 00:00 UTC の後にする。$way")"
exit 0
