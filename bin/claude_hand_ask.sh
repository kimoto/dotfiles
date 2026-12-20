#!/bin/bash
# Claude Code PreToolUse hook on the messages a claude.ai project thread sends
# the owner: counts each kind of hand the message asks for, so the asks that
# cost the owner most can be found and automated away. The owner's replies are
# kept elsewhere, but an ask that went unanswered leaves no reply to count.
#
# Sent: one hand_ask event per kind found, with hook.kind one of
#   paste       run or paste a command
#   permission  allow something in a dialog or a settings pane
#   login       sign in, a password, a code
#   merge       merge or press a PR button
#   physical    a phone, paper, a cable: hands away from the keyboard
#   decide      a decision card (every request_decision is one)
# The words are a rough net, read on imperative forms; a kind counts once per
# message, so a long message weighs no more than a short one.
# ⚠️ The message never leaves this script: only those fixed words.
# ⚠️ Never blocks or fails the call — every path exits 0 with no output.
set -uo pipefail

command -v jq >/dev/null 2>&1 || exit 0
input=$(cat) || exit 0
session=$(jq -r '.session_id // empty' <<<"$input" 2>/dev/null) || exit 0
tool=$(jq -r '.tool_name // empty' <<<"$input" 2>/dev/null) || exit 0
# The words the owner reads: a message's text, a card's question and options. Ids and URLs stay out.
text=$(jq -r '[.tool_input | (.text, .question, (.options[]? | .label, .consequence)) | strings] | join(" ")' \
  <<<"$input" 2>/dev/null) || exit 0

kinds=()
[[ $tool == *request_decision ]] && kinds+=(decide)
has() { grep -qiE "$1" <<<"$text"; }
has '貼って|貼り付けて|コピペして|ターミナルで|打って(ください|ね|ほしい)|paste (this|it|the)' && kinds+=(paste)
has '許可して|許可を(押|お願い)|承認して|(フルディスクアクセス|アクセシビリティ)を(許可|オン)|(click|press) allow' && kinds+=(permission)
has 'ログインして|サインインして|パスワードを|認証コード|2段階認証を|please (sign|log) in' && kinds+=(login)
has 'マージして|マージを押|press merge|please merge' && kinds+=(merge)
has '撮って|iPhone ?で(開|押|撮)|紙を(撮|探|出)|差し(替|込)えて|ケーブルを(挿|抜|つな)|電源を(入|切)' && kinds+=(physical)
[ ${#kinds[@]} -gt 0 ] || exit 0

lib="${0%/*}/claude_telemetry_lib.sh"
[ -r "$lib" ] || exit 0
# shellcheck source=bin/claude_telemetry_lib.sh
. "$lib"
for kind in "${kinds[@]}"; do
  telemetry_send hand_ask "$session" hook.kind "$kind"
done
exit 0
