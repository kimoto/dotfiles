#!/bin/bash

# What happened after Claude was stopped? For each tool call that a hook, auto
# mode or a permission rule refused, says whether the work went through later,
# so a guard that only costs a retry can be told from one that changes something.
#
# The outcome is worked out from what the session did next, never asked of
# anyone. It is a fact, not a verdict: same_call_passed under a guard meant to
# be answered once is that guard working; under one meant to hold, a false stop.
#   same_call_passed     the very same call went through later, nobody stepping in
#   owner_then_passed    a person wrote or pressed Allow in between, then it went through
#   changed_then_passed  a reworked version of the call went through soon after
#   other_route          the replacement the guard asks for was used instead
#   not_retried          the session went on without it
#   unknown              nothing followed, or the record is cut there
#
# Usage: claude_block_outcomes.sh [--since YYYY-MM-DD] [--each] [--] [FILE...]
#   FILE     transcripts, or saved pages of a cloud session's events; default
#            every *.jsonl under $CLAUDE_CONFIG_DIR/projects (or ~/.claude/projects)
#   --since  only calls stopped on or after this day (UTC)
#   --each   one line per stop, as <short hash of the call id>\t<guard>\t<why>\t<outcome>
# Output: <count>\t<guard>\t<why>\t<outcome>, most frequent first.
#
# ⚠️ Only words from the lists below are printed, never a command, a reason or a
#    path, so the output may be sent and kept.

set -euo pipefail

USAGE="usage: claude_block_outcomes.sh [--since YYYY-MM-DD] [--each] [--] [FILE...]"
since="" each=false
while [ "$#" -gt 0 ]; do
    case "$1" in
        --since)
            since="${2:-}"
            [[ "$since" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || { echo "$USAGE" >&2; exit 2; }
            shift 2
            ;;
        --each) each=true; shift ;;
        --) shift; break ;;
        --*) echo "$USAGE" >&2; exit 2 ;;
        *) break ;;
    esac
done

files=("$@")
if [ "${#files[@]}" -eq 0 ]; then
    dir="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects"
    while IFS= read -r f; do files+=("$f"); done < <(find "$dir" -name '*.jsonl' -type f 2>/dev/null)
fi
[ "${#files[@]}" -gt 0 ] || { echo "claude_block_outcomes: no transcripts" >&2; exit 1; }

# Two passes: the first keeps only what the second compares, one short row per
# call, result and person's message, so no transcript is held whole.
# shellcheck disable=SC2016 # jq program, not shell
rows='
    def events:
        if type == "array" then .[] | events
        elif (.ccr.data? // .data?) | type == "array" then (.ccr.data // .data)[] | events
        else . end;
    def text: if type == "string" then . elif type == "array" then ([.[]? | .text? // empty] | join(" ")) else "" end;
    def known($list): . as $w | if $list | index([$w]) then $w else "other" end;

    # Which guard, from the first words of its own message: Claude Code names
    # only the matcher ("PreToolUse:Bash"), not the script.
    def hook_guard:
        if test("reviewed for the owner.s private life") then ["privacy_check", "could_not_review"]
        elif test("found the owner.s private life") then ["privacy_check", "private_text"]
        elif test("^[^\\n]*gitleaks could not scan") then ["secret_scan", "could_not_scan"]
        elif test("gitleaks found what looks like a secret") then ["secret_scan", "secret_found"]
        elif test("Before opening the PR for ") then ["review_gate", "pr_text"]
        elif test("This push publishes ") then ["review_gate", "push_unreviewed"]
        elif test("create_trigger の一回きり") then ["send_later_gate", "cold_wake"]
        elif test("D1 の生 SQL は、先に") then ["d1_query_gate", "no_plan"]
        elif test("実行計画が SCAN") then ["d1_query_gate", "full_walk"]
        elif test("D1 の生 SQL は、") then ["d1_query_gate", "many_tables"]
        elif test("D1 の生 SQL で、") then ["d1_query_gate", "session_rows"]
        elif test("分前にも決定カードを出している") then ["card_pace", "second_card"]
        elif test("Make the worktree with|EnterWorktree") then ["worktree_guard", "main_checkout"]
        else ["other_hook", "other"] end;
    def classifier_why:
        (capture("\\[(?<c>[A-Za-z _-]{1,60})\\]").c // "" | ascii_downcase | gsub("[ -]"; "_"))
        | known(["destructive_or_unwanted_actions", "undermining_oversight", "unauthorized_access",
            "auto_mode_bypass", "unsanctioned_communication",
            "deception_or_mistreatment_of_humans", "sensitive_information_leakage",
            "cowork_scheduled_task_write", "cowork_scheduled_task_delete", "cowork_run_routine_now"]);
    # [guard, why] when the result is a refusal, else null. $d is the decision
    # Claude Code recorded with it; older transcripts have only the wording.
    def refusal($d; $failed):
        . as $t
        | (($d.reason_type // $d.reasonType // $d.source // "") | tostring) as $by
        | (($d.decision // "") | tostring | IN("reject", "deny")) as $refused
        | if ($refused or $failed) | not then null
          elif $by == "hook" or ($t | test("^[A-Za-z]+(:[^ ]+)? hook error")) then $t | hook_guard
          elif ($t | test("^(?!Exit code)[^\n]*auto mode classifier")) or ($refused and $by == "classifier") then
            ["auto_mode", (($t | classifier_why) as $why
                | if $why != "other" then $why
                  elif $t | test("built-in Claude Code safety check") then "built_in_check"
                  elif $t | test("unavailable|could not be (reached|evaluated)") then "unavailable"
                  else $why end)]
          elif ($t | test("^(The user doesn.t want to proceed|User rejected)")) or ($by | test("^user_(reject|abort)"))
          then ["person", "said_no"]
          elif $refused
            or ($t | test("^Permission (for this [a-z]+ was denied|to use .* (has been|was) denied)"))
            or ($t | test("^(?!Exit code)[^\n]*haven.t granted it"))
          then ["permission_rule", "denied"]
          else null end;

    # Whether a prompt is a person writing or pressing Allow. In a claude.ai
    # project most prompts are wakes, and only the tag that triggered one says
    # who sent it. What Claude Code writes in the person'"'"'s place (a notice, a
    # hook'"'"'s addition, the summary of a compacted session) is nobody'"'"'s word.
    def from_person($meta):
        gsub("\\s+"; " ") | sub("^ "; "")
        | if test("^Permission granted for this exact (command|call) only") then true
          elif $meta then false
          elif test("<(coordinator-)?relay[ >]") then test("<cited author=\"user\"")
          elif test("<wake[ >]") then
            [scan("<message(?: [^>]*)? trigger=\"true\"[^>]*>")]
            | length == 1 and (.[0] | contains(" from=\"human\"") and contains(" trust=\"principal\""))
          else test("^(<(task-notification|system-reminder|local-command|command-|cross-session-message)"
              + "|\\[(SYSTEM NOTIFICATION|MESSAGE FROM NON-USER|Request interrupted)|[A-Za-z]+ hook "
              + "|Tool loaded|Another Claude session sent a message"
              + "|This session is being continued)") | not end;

    # The call as compared: a Bash command without its spacing, else the input.
    def said: if (.input.command? | type) == "string" then .input.command | gsub("\\s+"; " ") else .input | tojson end;

    fromjson? | select(type == "object" or type == "array")
    | events | objects
    | (.timestamp // .created_at // "" | tostring | .[0:10]) as $day
    | (.permissionDecision? // null) as $local
    | (.isMeta? // false) as $meta
    | (.user.internal_anthropic_catchall // .assistant.internal_anthropic_catchall // .) as $b
    | ($b.message.role? // .type? // "") as $role
    | (try ([$b.tool_result_meta | arrays | .[] | objects | {key: .id, value: .permission_decision}] | from_entries)
        catch {}) as $decided
    | $b.message.content? as $content
    | if ($content | type) == "string" then
        select($role == "user" and ($content | from_person($meta))) | {k: "person"}
      else ($content | arrays | .[] | objects)
        | if .type == "tool_use" and (.id | type == "string") then
            {k: "call", id, name: (.name | tostring), said: said[0:4000]}
          elif .type == "tool_result" and (.tool_use_id | type == "string") then
            (($decided[.tool_use_id] // $local // {}) | if type == "object" then . else {} end) as $d
            | (.is_error == true) as $failed
            | {k: "result", id: .tool_use_id, day: $day, ok: ($failed | not),
                stop: (.content | text | .[0:4000] | sub("^[\\s\u001b]+"; "") | refusal($d; $failed))}
          elif .type == "text" and $role == "user" and (.text | tostring | from_person($meta)) then {k: "person"}
          elif .type == "text" and $role == "assistant" then {k: "said"}
          else empty end
      end'

# shellcheck disable=SC2016
judge='
    # How alike two calls are: shared words over all words of both.
    def words: [scan("[A-Za-z0-9_./:=-]+")] | unique;
    def alike($a; $b): ($a | words) as $x | ($b | words) as $y
        | ($x + $y | unique | length) as $all
        | if $all == 0 then 0 else (($x | length) + ($y | length) - $all) / $all end;
    # What the hook watches for: a retry is the same step even when the text
    # around it (a message, a path) is rewritten.
    def step($guard): {
        privacy_check: "\\b(git\\b[^;&|]*\\b(commit|push)|gh +(api|pr|issue|release|gist|repo))\\b",
        secret_scan: "\\bgit\\b[^;&|]*\\bcommit\\b",
        review_gate: "\\b(git\\b[^;&|]*\\bpush|gh +(api|pr))\\b"}[$guard];
    def kinds($re): [match($re; "g").string | [scan("^[a-z]+|[a-z]+$")] | join(" ")] | unique;
    # A guard that names its replacement.
    def instead($guard): {send_later_gate: "create_trigger$"}[$guard];

    # A result read twice (overlapping pages, a resumed session) counts once.
    reduce .[] as $r ({seen: {}, out: []};
        if $r.k == "result" or $r.k == "call" then
            "\($r.k) \($r.id)" as $key
            | if .seen[$key] then . else .seen[$key] = true | .out += [$r] end
        else .out += [$r] end)
    | .out as $e
    | (reduce $e[] as $r ({}; if $r.k == "call" then .[$r.id] = $r else . end)) as $call
    | range($e | length) as $i | $e[$i]
    | select(.k == "result" and .stop != null and ($since == "" or .day >= $since))
    | . as $stop | .stop[0] as $guard | $call[.id] as $was
    | $e[$i + 1:] as $after
    | [range($after | length) as $j | $after[$j] | select(.k == "result" and .ok and .stop == null)
        | $call[.id] | select(. != null) + {at: $j}] as $passed
    # not_retried runs high: a later retry, or the same end by another tool, is not seen.
    # 40: far enough for rework after a stop, near enough that a later, unrelated push is not taken for a retry.
    | ([$after[] | select(.k == "result")][0:40] | map(.id)) as $soon
    | (if $was == null then null else
        ([$passed[] | select(.name == $was.name and .said == $was.said)][0]
            | if . then {how: "same_call_passed", at} else null end)
        // ([$passed[] | select(.id as $id | $soon | index([$id]))
            | select((instead($guard) as $re | $re != null and (.name | test($re))))][0]
            | if . then {how: "other_route", at} else null end)
        // ([$passed[] | select(.id as $id | $soon | index([$id])) | select(.name == $was.name)
            | select(.said as $s
                | alike($s; $was.said) >= 0.5
                or (step($guard) as $re | $re != null and any($s | kinds($re)[]; IN($was.said | kinds($re)[]))))][0]
            | if . then {how: "changed_then_passed", at} else null end)
      end) as $hit
    | (if $was == null or ($after | length) == 0 then "unknown"
       elif $hit == null then "not_retried"
       elif $hit.how != "other_route"
            and ([$after[0:$hit.at][] | select(.k == "person")] | length) > 0 then "owner_then_passed"
       else $hit.how end) as $outcome
    | [$stop.id, $guard, $stop.stop[1], $outcome] | @tsv'

refused_words='hook error|auto mode classifier|was denied|been denied|granted it|want to proceed'
refused_words+='|User rejected|"decision": ?"(reject|deny)"'
for f in "${files[@]}"; do
    # Most transcripts hold no stop; leave before parsing one.
    grep -qE "$refused_words" \
        -- "$f" 2>/dev/null || continue
    jq -cR "$rows" <"$f" 2>/dev/null | jq -rs --arg since "$since" "$judge" ||
        echo "claude_block_outcomes: cannot read one transcript, left out" >&2
done | tr -d '\r' | awk -F '\t' ' # tr: a native jq.exe under Git Bash ends each line with CR LF
    # A stop in two files (overlapping pages, a resumed session) counts
    # once, by the file that saw most of what followed.
    function known(o) { return o == "unknown" ? 0 : o == "not_retried" ? 1 : 2 }
    !($1 in row) { ids[++n] = $1 }
    !($1 in row) || known($4) > known(last[$1]) { row[$1] = $0; last[$1] = $4 }
    END { for (i = 1; i <= n; i++) print row[ids[i]] }
' | if $each; then
    while IFS=$'\t' read -r id rest; do
        printf '%s\t%s\n' "$(printf '%s' "$id" | { sha256sum 2>/dev/null || shasum -a 256; } | cut -c1-12)" "$rest"
    done
else
    cut -f2- | LC_ALL=C sort | uniq -c | LC_ALL=C sort -k1,1nr -k2 |
        awk '{ n = $1; sub(/^ *[0-9]+ /, ""); printf "%d\t%s\n", n, $0 }'
fi
