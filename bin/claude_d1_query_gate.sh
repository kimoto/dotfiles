#!/bin/sh
# Claude Code PreToolUse hook (cloud sessions, matcher ^mcp__.*__d1_database_query$):
# lets a hand-written D1 query through only when it names one table once, its
# plan was looked at first and seeks an index, and only until this session has
# read its share of the day's free rows.
#
# Why: D1 bills the rows a query walks, not the rows it returns, and the free
# plan's 5M a day is one pot for every database on the account; once it is
# empty they all refuse until 00:00 UTC. A self-join over 600 rows walked 4M in
# under a second. A query over one table cannot cost more than that table.
# The plan alone would not have caught that join (every step was an index
# seek), but it does catch the other costly shape, a window that walks a whole
# table, and asking for one is free.
#
# ⚠️ Counts FROM, JOIN and the commas between tables; it does not parse SQL.
#    What it cannot be sure of is stopped, and the way round is always open:
#    fetch the rows once and join them in a local SQLite.
# ⚠️ Knows this session's reads only, from the rows_read in earlier answers.
# ⚠️ A small table may be walked: the query says so in a comment (`walk ok`).
# ⚠️ Fails open on a payload or transcript it cannot read.
set -u

# A fifth of the free 5M: room for a real look, and five such sessions still
# fit in a day.
MAX_ROWS="${CLAUDE_D1_SESSION_ROWS:-1000000}"
case "$MAX_ROWS" in *[!0-9]*) MAX_ROWS=1000000 ;; esac
# Sibling scripts sit next to the real file, not next to a link to it.
here=$(dirname "$(readlink -f "$0" 2>/dev/null || printf %s "$0")")

command -v jq >/dev/null 2>&1 || exit 0
payload=$(cat 2>/dev/null) || exit 0

# split_quotes: calls comments .comment and quoted text .quoted, whichever opens
# first, so that neither is looked for inside the other.
# shellcheck disable=SC2016 # jq source, not shell
split_quotes='"(?<comment>--[^\n]*|/\\*(?:[^*]|\\*(?!/))*\\*/)"
      + "|(?<quoted>\u0027(?:[^\u0027]|\u0027\u0027)*\u0027|\"[^\"]*\"|`[^`]*`|\\[[^\\]]*\\])"'

# "ok", "plan" for a query that only asks for one, or "joins" for more than one
# table reference or statement. Text in quotes and comments goes first, in one
# pass, so a word or a quote inside them is not counted.
shape=$(printf '%s' "$payload" | jq -r '
  select(.hook_event_name == "PreToolUse") | .tool_input.sql | select(type == "string")
  | gsub('"$split_quotes"';
      if .comment then " " else " q " end)
  | ascii_downcase | gsub("\\bdistinct\\s+from\\b|\\bjson_(?:each|tree)\\s*\\((?:[^()]|\\([^()]*\\))*\\)"; " q ")
  | if test(";\\s*[^;\\s]") or test("\\bfrom\\s*\\((?!\\s*select\\b)") then "joins"
    elif test("\\A\\s*explain\\s+query\\s+plan\\b") then "plan"
    elif ([scan("\\bfrom\\b|\\bjoin\\b|\\A\\s*update\\b")] | length) > 1 then "joins"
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
      if $c.type == "tool_use" and (($c.name // "") | endswith("__d1_database_query")) then .[$c.id] //= 0
      elif $c.type == "tool_result" and has($c.tool_use_id // "") then
        .[$c.tool_use_id] = ([$c.content | if type == "string" then . else (.[]? | .text? // empty) end
          | scan("rows_read\\\\*\"\\s*:\\s*([0-9]+)")[0] | tonumber] | add // 0)
      else . end) | add // 0' 2>/dev/null
}

# What this session's EXPLAIN QUERY PLAN of the same query answered: "none",
# "walk <table>" for a full pass, or "seek". An empty plan is an answer too, and
# hides a full pass for all but the statements that only add a row or a table.
plan_seen() {
  grep -F d1_database_query "$transcript" 2>/dev/null >/dev/null || { echo none; return 0; }
  sql=$(printf '%s' "$payload" | jq -r .tool_input.sql)
  grep -E 'd1_database_query|detail|results' "$transcript" | jq -Rnr --arg sql "$sql" '
    def plain: gsub('"$split_quotes"'; if .comment then " " else .quoted end)
      | gsub("[\\s;]+"; " ") | sub("^ "; "") | sub(" $"; "");
    ($sql | plain) as $want
    | reduce (inputs | fromjson? | .message.content? | arrays | .[] | objects) as $c ({ids: {}, plan: null};
        if $c.type == "tool_use" and (($c.name // "") | endswith("__d1_database_query"))
          and (($c.input.sql? // "") | tostring | plain | test("\\Aexplain query plan "; "i")
            and sub("\\Aexplain query plan "; ""; "i") == $want) then .ids[$c.id] = true
        elif $c.type == "tool_result" and (.ids[$c.tool_use_id // ""] // false) then
          ([$c.content | if type == "string" then . else (.[]? | .text? // empty) end] | join(" ")) as $t
          | if ($t | test("\"detail\"|\"results\"\\s*:\\s*\\[\\s*\\]")) then .plan = $t else . end
        else . end)
    | if .plan == null then "none"
      elif (.plan | contains("\"detail\"") | not) then
        if $want | test("\\A(?:insert|replace|create\\s+table)\\b"; "i") then "seek" else "walk ?" end
      else ([.plan | scan("\"detail\"\\s*:\\s*\"SCAN (?!CONSTANT ROW)([^ \"]+)")[0]][0]) as $w
        | if $w then "walk \($w)" else "seek" end end' 2>/dev/null
}

deny() {
  # In the background: a slow report must not run the hook past its timeout and lose the decision.
  ("$here/claude_hook_report.sh" d1_query_gate "$1" "$session" >/dev/null 2>&1 &)
  jq -cn --arg r "$2" '{hookSpecificOutput: {hookEventName: "PreToolUse",
    permissionDecision: "deny", permissionDecisionReason: $r}}'
  exit 0
}

[ "$shape" != plan ] || exit 0
way='要る行を日付などで絞って1回だけ取り、手元の SQLite に入れて結合・集計する。'
if [ "$shape" = joins ]; then
  deny many_tables "$(printf '%s' \
    'D1 の生 SQL は、表を1回だけ読む形に限る（JOIN・副問い合わせ・WITH・表の並べ書き・; でつないだ2文目は止める）。' \
    '読んだ行はかけ算で増え、1日の無料枠はアカウント全体で1つなので、' \
    "使い切ると全部の DB が 00:00 UTC まで止まる。$way")"
fi
used=$(rows_read)
case "$used" in ''|*[!0-9]*) exit 0 ;; esac
[ "$used" -lt "$MAX_ROWS" ] || deny session_rows "$(printf '%s' \
  "D1 の生 SQL で、このセッションはもう $used 行を読んだ（1セッションの上限 $MAX_ROWS 行）。" \
  "取ってある行で答えるか、続きは 00:00 UTC の後にする。$way")"
[ -r "$transcript" ] || exit 0
case "$(plan_seen)" in
none)
  deny no_plan "$(printf '%s' \
    'D1 の生 SQL は、先に同じ文の頭に EXPLAIN QUERY PLAN を付けて実行計画を見る（読んだ行は 0 のまま）。' \
    'SEARCH なら同じ文をそのまま流せる。')" ;;
walk*)
  printf '%s' "$payload" | jq -e '[.tool_input.sql | match('"$split_quotes"'; "g").captures[]
      | select(.name == "comment").string // ""] | any(test("walk ok"; "i"))' >/dev/null 2>&1 ||
    deny full_walk "$(printf '%s' \
      '実行計画が SCAN か空（表の全行を読みうる）。索引の先頭の列でも絞る。' \
      "全行でも小さい表なら、文に /* walk ok: 約N行 */ を足せば通る。$way")" ;;
esac
exit 0
