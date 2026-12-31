#!/usr/bin/env bats

# Tests for hammerspoon/translate.py — what it sends to the API, against a
# stub SDK, since the real call needs a key and the Mac's clipboard and dialog
# tools. What must hold: the target language follows the text (Japanese →
# English, anything else → Japanese) unless --to fixes it, an image goes as
# a base64 block, and the key comes from the Keychain only — never from the
# environment, where every child process would see it. The settings form's
# saves keep the rest of config.toml, and put the key in the Keychain on stdin.

bats_require_minimum_version 1.5.0

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  SCRIPT="$REPO_ROOT/hammerspoon/translate.py"
  TMP="$(mktemp -d)"
  export REQUEST="$TMP/request.json"

  # The SDK: record the stream() call, answer with a fixed translation that
  # arrives in two pieces.
  mkdir -p "$TMP/py"
  cat >"$TMP/py/anthropic.py" <<'EOF'
import json, os
class APIStatusError(Exception):
    def __init__(self, message="boom", status_code=500):
        self.message, self.status_code = message, status_code
class AuthenticationError(APIStatusError): pass
class RateLimitError(APIStatusError): pass
class APIConnectionError(Exception): pass
def _raise_stub_error():
    if os.environ.get("STUB_ERROR"):
        raise globals()[os.environ["STUB_ERROR"]]()
class _Obj:
    def __init__(self, **kw): self.__dict__.update(kw)
class _Stream:
    # STUB_TEXT replaces the answer, for a test that needs a particular one.
    text_stream = [os.environ["STUB_TEXT"]] if os.environ.get("STUB_TEXT") else ["TRANS", "LATED"]
    def __enter__(self): return self
    def __exit__(self, *exc): return False
    def get_final_message(self):
        text = os.environ.get("STUB_TEXT") or "TRANSLATED"
        return _Obj(stop_reason="end_turn", content=[_Obj(type="text", text=text)])
class _Messages:
    def stream(self, **kw):
        with open(os.environ["REQUEST"], "w") as f:
            json.dump(kw, f)
        _raise_stub_error()
        return _Stream()
class Anthropic:
    # The key file says which credential came: the key, the sign-in's profile,
    # or, given neither, the environment's key, as the real SDK would take it.
    def __init__(self, api_key=None, base_url=None, profile=None):
        if profile and os.environ.get("STUB_CREDENTIALS_ERROR"):
            raise CredentialsError()
        used = api_key or (profile and "profile:" + profile) or "env:" + os.environ.get("ANTHROPIC_API_KEY", "")
        with open(os.environ["REQUEST"] + ".key", "w") as f:
            f.write(used)
        with open(os.environ["REQUEST"] + ".base", "w") as f:
            f.write(str(base_url))
        self.beta = _Obj(messages=_Messages())
# `ant auth login`'s profile: STUB_SIGNED_IN names it, unset is signed out.
import pathlib, sys, types
class AnthropicError(Exception): pass
class CredentialsError(AnthropicError): pass
class CredentialsFile:
    def __init__(self, profile=None):
        self.profile = profile or os.environ.get("STUB_SIGNED_IN") or "default"
        self.config_path = pathlib.Path(os.environ["ANT_DIR"], "configs", self.profile + ".json")
        self.resolved_base_url = os.environ.get("STUB_PROFILE_BASE")
lib = types.ModuleType("anthropic.lib")
lib.credentials = types.ModuleType("anthropic.lib.credentials")
lib.credentials.CredentialsFile = CredentialsFile
sys.modules["anthropic.lib"], sys.modules["anthropic.lib.credentials"] = lib, lib.credentials
EOF

  # The OpenAI SDK the same way: the Responses API's streamed events.
  cat >"$TMP/py/openai.py" <<'EOF'
import json, os
class APIStatusError(Exception):
    def __init__(self, message="boom", status_code=500):
        self.message, self.status_code = message, status_code
class AuthenticationError(APIStatusError): pass
class RateLimitError(APIStatusError): pass
class APIConnectionError(Exception): pass
def _raise_stub_error():
    if os.environ.get("STUB_ERROR"):
        raise globals()[os.environ["STUB_ERROR"]]()
class _Obj:
    def __init__(self, **kw): self.__dict__.update(kw)
class _Responses:
    def create(self, **kw):
        with open(os.environ["REQUEST"], "w") as f:
            json.dump(kw, f)
        _raise_stub_error()
        events = [_Obj(type="response.created"),
                  _Obj(type="response.output_text.delta", delta="TRANS"),
                  _Obj(type="response.output_text.delta", delta="LATED")]
        if os.environ.get("STUB_REFUSAL"):
            events = [_Obj(type="response.refusal.delta", delta="No."),
                      _Obj(type="response.refusal.done", refusal="No."),
                      _Obj(type="response.completed")]
        if os.environ.get("STUB_INCOMPLETE"):
            details = _Obj(reason="max_output_tokens")
            events.append(_Obj(type="response.incomplete", response=_Obj(incomplete_details=details)))
        return iter(events)
class OpenAI:
    def __init__(self, api_key, base_url=None):
        with open(os.environ["REQUEST"] + ".key", "w") as f:
            f.write(api_key)
        with open(os.environ["REQUEST"] + ".base", "w") as f:
            f.write(str(base_url))
        self.responses = _Responses()
EOF

  # The macOS tools it shells out to. `security` answers only when the test
  # puts a key in the stub Keychain, and names the account (-a) it was asked
  # for in the key, so a test can see which entry was read.
  mkdir -p "$TMP/bin"
  cat >"$TMP/bin/security" <<'EOF'
#!/bin/sh
[ -n "$STUB_KEYCHAIN" ] || exit 44
account=none
while [ $# -gt 0 ]; do
  [ "$1" = "-a" ] && account="$2"
  shift
done
echo "$STUB_KEYCHAIN:$account"
EOF
  printf '#!/bin/sh\necho clipboard text\n' >"$TMP/bin/pbpaste"
  printf '#!/bin/sh\ncat >"$CLIPBOARD"\n' >"$TMP/bin/pbcopy"
  printf '#!/bin/sh\nexit 0\n' >"$TMP/bin/osascript"
  chmod +x "$TMP/bin/"*

  # HOME too: the config file and instructions are read from under it, and
  # the machine's own must not decide what these tests send. The interpreter
  # is pinned first, since a version manager's shim reads its state from HOME.
  ln -s "$(python3 -c 'import sys; print(sys.executable)')" "$TMP/bin/python3"
  mkdir -p "$TMP/home/.local/share/desktop-translate"
  CONFIG="$TMP/home/.local/share/desktop-translate/config.toml"
  STYLE="$TMP/home/.local/share/desktop-translate/style.md"
  INSTRUCTIONS="$TMP/home/.local/share/desktop-translate/instructions.txt"
  LAST_REWRITE="$TMP/home/.local/share/desktop-translate/last-rewrite.json"
  EDITS="$TMP/home/.local/share/desktop-translate/rewrite-edits.jsonl"
  export CLIPBOARD="$TMP/clipboard"
  export PATH="$TMP/bin:$PATH" PYTHONPATH="$TMP/py:$REPO_ROOT/hammerspoon"
  export STUB_KEYCHAIN=sk-from-keychain HOME="$TMP/home"
  export ANT_DIR="$TMP/ant"
  # The machine's endpoint would decide where the ant sign-in may go.
  unset ANTHROPIC_BASE_URL OPENAI_BASE_URL
}

teardown() {
  rm -rf "$TMP"
}

# Prints one block of the recorded user message: its text, or the image's
# media type.
request_block() {
  python3 - "$REQUEST" "$1" <<'PY'
import json, sys
for block in json.load(open(sys.argv[1]))["messages"][0]["content"]:
    if block["type"] == sys.argv[2]:
        print(block["text"] if block["type"] == "text" else block["source"]["media_type"])
PY
}

request_text() {
  request_block text
}

@test "English text is sent to be translated into Japanese" {
  run python3 "$SCRIPT" --quiet "The quick brown fox"
  [ "$status" -eq 0 ]
  [ "$output" = "TRANSLATED" ]
  [[ "$(request_text)" == "Translate the following into Japanese."* ]]
}

@test "Japanese text is sent to be translated into English, despite English names in it" {
  run python3 "$SCRIPT" --quiet "今日は Claude Code と Hammerspoon を設定した"
  [ "$status" -eq 0 ]
  [[ "$(request_text)" == "Translate the following into English."* ]]
}

@test "Chinese text with no kana leaves the target language to the model" {
  run python3 "$SCRIPT" --quiet "今天天气很好，我们去公园吧。"
  [ "$status" -eq 0 ]
  local rule="If it is mostly Japanese, translate into English; otherwise translate into Japanese."
  [[ "$(request_text)" == "Translate the following. $rule"* ]]
}

@test "--to fixes the target language" {
  run python3 "$SCRIPT" --quiet --to en "The quick brown fox"
  [ "$status" -eq 0 ]
  [[ "$(request_text)" == "Translate the following into English."* ]]
}

@test "--clipboard reads the clipboard, not stdin" {
  run bash -c 'echo "from stdin" | python3 "$0" --quiet --clipboard' "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$(request_text)" == *"clipboard text"* ]]
  [[ "$(request_text)" != *"from stdin"* ]]
}

@test "an image goes as a base64 block and leaves the language to the model" {
  printf '\x89PNG fake' >"$TMP/shot.png"
  run python3 "$SCRIPT" --quiet --image "$TMP/shot.png"
  [ "$status" -eq 0 ]
  [ "$(request_block image)" = "image/png" ]
  [[ "$(request_text)" == *"If it is mostly Japanese"* ]]
}

@test "the key comes from the Keychain" {
  run python3 "$SCRIPT" --quiet "hello"
  [ "$status" -eq 0 ]
  [ "$(cat "$REQUEST.key")" = "sk-from-keychain:anthropic" ]
  [ "$(cat "$REQUEST.base")" = "None" ]
}

@test "the instructions file is appended to the system prompt" {
  echo "Use the glossary." >"$INSTRUCTIONS"
  run python3 "$SCRIPT" --quiet "hello"
  [ "$status" -eq 0 ]
  [[ "$(request_system)" == *$'\n\nUse the glossary.' ]]
}

@test "no key in the Keychain fails, even with keys in the environment" {
  STUB_KEYCHAIN=""
  export ANTHROPIC_API_KEY=x DESKTOP_TRANSLATE_API_KEY=x
  run python3 "$SCRIPT" --quiet "hello"
  [ "$status" -eq 1 ]
  [ ! -e "$REQUEST.key" ]
  [[ "$output" == *"security add-generic-password -s desktop-translate -a anthropic -w"* ]]
  [[ "$output" == *"ant auth login" ]]
}

signed_in() {
  export STUB_SIGNED_IN=work
  mkdir -p "$ANT_DIR/configs"
  printf '{"authentication": {"type": "%s"}}' "${1:-user_oauth}" >"$ANT_DIR/configs/work.json"
}

@test "no key in the Keychain uses the ant sign-in, and nothing from the environment" {
  STUB_KEYCHAIN=""
  signed_in
  export ANTHROPIC_API_KEY=x
  run python3 "$SCRIPT" --quiet "hello"
  [ "$status" -eq 0 ]
  [ "$(cat "$REQUEST.key")" = "profile:work" ]
  [ "$(cat "$REQUEST.base")" = "https://api.anthropic.com" ]
}

@test "a federation profile, or one pinned to another host, does not count as a sign-in" {
  STUB_KEYCHAIN=""
  signed_in oidc_federation
  run python3 "$SCRIPT" --quiet "hello"
  [ "$status" -eq 1 ]
  [ ! -e "$REQUEST.key" ]
  signed_in
  export STUB_PROFILE_BASE=https://proxy.example
  run python3 "$SCRIPT" --quiet "hello"
  [ "$status" -eq 1 ]
  [ ! -e "$REQUEST.key" ]
}

@test "a sign-in the SDK cannot use says to sign in again" {
  STUB_KEYCHAIN=""
  signed_in
  export STUB_CREDENTIALS_ERROR=1
  run python3 "$SCRIPT" --quiet "hello"
  [ "$status" -eq 1 ]
  [[ "$output" == *"ant のサインインを使えません"* ]]
}

@test "a refused Keychain key says to switch to the ant sign-in when it would work" {
  signed_in
  export STUB_ERROR=AuthenticationError
  run python3 "$SCRIPT" --quiet "hello"
  [ "$status" -eq 1 ]
  [[ "$output" == *"認証を OAuth にして保存"* ]]
  rm "$ANT_DIR/configs/work.json"
  run python3 "$SCRIPT" --quiet "hello"
  [[ "$output" != *"OAuth"* ]]
}

@test "the sign-in is not suggested where it would not be used" {
  STUB_KEYCHAIN=""
  printf 'base_url = "https://llm.example/v1"\n' >"$CONFIG"
  run python3 "$SCRIPT" --quiet "hello"
  [ "$status" -eq 1 ]
  [[ "$output" != *"ant auth login"* ]]
}

@test "a key in the Keychain wins over the ant sign-in" {
  signed_in
  run python3 "$SCRIPT" --quiet "hello"
  [ "$status" -eq 0 ]
  [ "$(cat "$REQUEST.key")" = "sk-from-keychain:anthropic" ]
}

@test "auth = sign-in uses the ant sign-in even with a key in the Keychain" {
  signed_in
  printf 'auth = "sign-in"\n' >"$CONFIG"
  run python3 "$SCRIPT" --quiet "hello"
  [ "$status" -eq 0 ]
  [ "$(cat "$REQUEST.key")" = "profile:$STUB_SIGNED_IN" ]
}

@test "auth = sign-in without a sign-in says to sign in and never falls back to the key" {
  printf 'auth = "sign-in"\n' >"$CONFIG"
  run python3 "$SCRIPT" --quiet "hello"
  [ "$status" -eq 1 ]
  [ ! -e "$REQUEST.key" ]
  [[ "$output" == *"ブラウザでサインイン"* ]]
}

@test "auth = sign-in with a custom endpoint, or an unknown auth, is refused" {
  signed_in
  printf 'auth = "sign-in"\nbase_url = "https://llm.example/v1"\n' >"$CONFIG"
  run python3 "$SCRIPT" --quiet "hello"
  [ "$status" -eq 1 ]
  [ ! -e "$REQUEST.key" ]
  printf 'auth = "magic"\n' >"$CONFIG"
  run python3 "$SCRIPT" --quiet "hello"
  [ "$status" -eq 1 ]
  [ ! -e "$REQUEST.key" ]
}

@test "the ant sign-in never goes to a custom endpoint, from the config or the environment" {
  STUB_KEYCHAIN=""
  signed_in
  printf 'base_url = "https://llm.example/v1"\n' >"$CONFIG"
  run python3 "$SCRIPT" --quiet "hello"
  [ "$status" -eq 1 ]
  [ ! -e "$REQUEST.key" ]
  : >"$CONFIG"
  run env ANTHROPIC_BASE_URL=https://env.example python3 "$SCRIPT" --quiet "hello"
  [ "$status" -eq 1 ]
  [ ! -e "$REQUEST.key" ]
}

@test "--screen and --image together are refused, and the image is left alone" {
  printf '\x89PNG fake' >"$TMP/mine.png"
  run python3 "$SCRIPT" --quiet --screen --image "$TMP/mine.png"
  [ "$status" -ne 0 ]
  [ -e "$TMP/mine.png" ]
}

# Prints one field of the recorded Responses API request.
openai_field() {
  python3 - "$REQUEST" "$1" <<'PY'
import json, sys
req = json.load(open(sys.argv[1]))
part = {p["type"]: p for p in req["input"][0]["content"]}
print({
    "model": req.get("model"),
    "text": part.get("input_text", {}).get("text"),
    "image": (part.get("input_image", {}).get("image_url") or "")[:22],
    "reasoning": req.get("reasoning"),
}[sys.argv[2]])
PY
}

@test "a custom endpoint in the config gets the request, with its own key" {
  printf 'provider = "openai"\nbase_url = "https://gw.example/v1"\nmodel = "some-model"\n' >"$CONFIG"
  run python3 "$SCRIPT" --quiet "The quick brown fox"
  [ "$status" -eq 0 ]
  [ "$output" = "TRANSLATED" ]
  [ "$(cat "$REQUEST.base")" = "https://gw.example/v1" ]
  [ "$(cat "$REQUEST.key")" = "sk-from-keychain:openai" ]
  [ "$(openai_field model)" = "some-model" ]
  [[ "$(openai_field text)" == "Translate the following into Japanese."* ]]
  [ "$(openai_field reasoning)" = "None" ]
}

@test "an image goes to a custom endpoint as a data URL" {
  printf 'provider = "openai"\nmodel = "some-model"\n' >"$CONFIG"
  printf '\x89PNG fake' >"$TMP/shot.png"
  run python3 "$SCRIPT" --quiet --image "$TMP/shot.png"
  [ "$status" -eq 0 ]
  [ "$(openai_field image)" = "data:image/png;base64," ]
}

@test "an answer cut short by a custom endpoint says so" {
  printf 'provider = "openai"\nmodel = "some-model"\n' >"$CONFIG"
  STUB_INCOMPLETE=1 run python3 "$SCRIPT" --quiet "hello"
  [ "$status" -eq 0 ]
  [[ "$output" == *"途中で切れました"* ]]
}

@test "a refusal from a custom endpoint fails instead of passing as an empty translation" {
  printf 'provider = "openai"\nmodel = "some-model"\n' >"$CONFIG"
  STUB_REFUSAL=1 run python3 "$SCRIPT" --quiet "hello"
  [ "$status" -eq 1 ]
  [[ "$output" == *"断られました"* ]]
}

@test "provider openai without a model is refused before anything is sent" {
  printf 'provider = "openai"\nbase_url = "https://gw.example/v1"\n' >"$CONFIG"
  run python3 "$SCRIPT" --quiet "hello"
  [ "$status" -eq 1 ]
  [[ "$output" == *"model"* ]]
  [ ! -e "$REQUEST" ]
}

@test "an Anthropic-compatible custom endpoint only moves the base URL" {
  printf 'base_url = "https://gw.example"\n' >"$CONFIG"
  run python3 "$SCRIPT" --quiet "hello"
  [ "$status" -eq 0 ]
  [ "$(cat "$REQUEST.base")" = "https://gw.example" ]
  [ "$(cat "$REQUEST.key")" = "sk-from-keychain:anthropic" ]
}

# Each SDK error the stub raises, and the message it must turn into.
api_errors_fail_with_their_message() {
  local error expected
  while read -r error expected; do
    STUB_ERROR="$error" run python3 "$SCRIPT" --quiet "hello"
    [ "$status" -eq 1 ] || { echo "$error: status $status"; return 1; }
    [[ "$output" == *"$expected"* ]] || { echo "$error: $output"; return 1; }
  done <<'EOF'
AuthenticationError API キーが無効です
RateLimitError レート制限に当たりました
APIStatusError API エラー 500: boom
APIConnectionError API に接続できません
EOF
}

@test "each API error fails with its own message" {
  api_errors_fail_with_their_message
}

@test "each API error from a custom endpoint fails with its own message" {
  printf 'provider = "openai"\nmodel = "some-model"\n' >"$CONFIG"
  api_errors_fail_with_their_message
}

# --rewrite: rough notes → a message in the user's voice, from a style file
# that stays on the machine, or in a plain voice without one.

request_system() {
  python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["system"])' "$REQUEST"
}

# One top-level field of the recorded request, as Python prints it; None when absent.
request_field() {
  python3 -c 'import json, sys; print(json.load(open(sys.argv[1])).get(sys.argv[2]))' "$REQUEST" "$1"
}

@test "--rewrite asks for the notes rewritten, not translated" {
  echo "Ends sentences with ー." >"$STYLE"
  run python3 "$SCRIPT" --quiet --rewrite "明日 MTG 15時→16時 / 資料あとで"
  [ "$status" -eq 0 ]
  [[ "$(request_text)" == "Rewrite these notes as one message."*"明日 MTG 15時→16時 / 資料あとで" ]]
  [[ "$(request_text)" != *"Translate"* ]]
}

@test "--rewrite puts the style file in the instructions, and forbids adding facts" {
  echo "Ends sentences with ー." >"$STYLE"
  run python3 "$SCRIPT" --quiet --rewrite "hello"
  [ "$status" -eq 0 ]
  [[ "$(request_system)" == *"Ends sentences with ー."* ]]
  [[ "$(request_system)" == *"add no facts that are not there"* ]]
}

@test "--rewrite without a style file still rewrites, as tidy bullets that add no facts" {
  run python3 "$SCRIPT" --quiet --rewrite "hello"
  [ "$status" -eq 0 ]
  [ "$output" = "TRANSLATED" ]
  [[ "$(request_system)" == *"Keep it as bullet points"* ]]
  [[ "$(request_system)" == *"add no facts that are not there"* ]]
  [[ "$(request_system)" != *"style guide"* ]]
}

@test "--rewrite copies the message, with the translation's key" {
  echo "Plain." >"$STYLE"
  run python3 "$SCRIPT" --quiet --rewrite --clipboard
  [ "$status" -eq 0 ]
  [ "$output" = "TRANSLATED" ]
  [[ "$(request_text)" == *"clipboard text"* ]]
  [ "$(cat "$CLIPBOARD")" = "TRANSLATED" ]
  [ "$(cat "$REQUEST.key")" = "sk-from-keychain:anthropic" ]
}

@test "--rewrite goes to a custom endpoint with the style in its instructions" {
  echo "Ends sentences with ー." >"$STYLE"
  printf 'provider = "openai"\nmodel = "some-model"\n' >"$CONFIG"
  run python3 "$SCRIPT" --quiet --rewrite "hello"
  [ "$status" -eq 0 ]
  python3 -c 'import json, sys; assert "Ends sentences with" in json.load(open(sys.argv[1]))["instructions"]' "$REQUEST"
}

@test "--rewrite with --to is refused" {
  echo "Plain." >"$STYLE"
  run python3 "$SCRIPT" --quiet --rewrite --to en "hello"
  [ "$status" -ne 0 ]
  [ ! -e "$REQUEST" ]
}

# --reply and --summarize: the same path as --rewrite, each with its own ask.

@test "--reply drafts a reply in the user's style, leaving decisions to them" {
  echo "Ends sentences with ー." >"$STYLE"
  run python3 "$SCRIPT" --quiet --reply "明日来られますか？"
  [ "$status" -eq 0 ]
  [[ "$(request_text)" == "Draft my reply to this message."*"明日来られますか？" ]]
  [[ "$(request_system)" == *"Ends sentences with ー."* ]]
  [[ "$(request_system)" == *"decide nothing on the user's behalf"* ]]
}

@test "--reply without a style file fails before anything is sent" {
  run python3 "$SCRIPT" --quiet --reply "hello"
  [ "$status" -eq 1 ]
  [[ "$output" == *"style.md"* ]]
  [ ! -e "$REQUEST" ]
}

@test "--summarize needs no style file and asks for Japanese whatever the text" {
  run python3 "$SCRIPT" --quiet --summarize "A long English thread"
  [ "$status" -eq 0 ]
  [[ "$(request_text)" == "Summarize this."*"A long English thread" ]]
  [[ "$(request_system)" == *"in Japanese"* ]]
  [[ "$(request_system)" == *"at most five"*"half the length"* ]]
  [[ "$(request_system)" != *"Style guide"* ]]
}

# The popup shows text as it is: on the Mac both models bolded labels with **.
@test "a rewrite asks for plain text, a reply or summary for light Markdown, the rest for neither" {
  echo "Plain." >"$STYLE"
  run python3 "$SCRIPT" --quiet --rewrite "hello"
  [[ "$(request_system)" == *"no Markdown"* ]]
  local job
  for job in --reply --summarize; do
    run python3 "$SCRIPT" --quiet "$job" "hello"
    [ "$status" -eq 0 ] || { echo "$job: $output"; return 1; }
    [[ "$(request_system)" == *"light Markdown"* ]] || { echo "$job asks for none"; return 1; }
    [[ "$(request_system)" != *"no Markdown"* ]]
  done
  for job in --proofread --to=ja; do
    run python3 "$SCRIPT" --quiet "$job" "hello"
    [[ "$(request_system)" != *"Markdown"* ]] || { echo "$job asks for marks"; return 1; }
  done
}

@test "two jobs at once are refused" {
  echo "Plain." >"$STYLE"
  run python3 "$SCRIPT" --quiet --rewrite --summarize "hello"
  [ "$status" -ne 0 ]
  [ ! -e "$REQUEST" ]
}

@test "--proofread fixes slips only, without the style file" {
  run python3 "$SCRIPT" --quiet --proofread "明日わ休みです"
  [ "$status" -eq 0 ]
  [[ "$(request_text)" == "Proofread this."*"明日わ休みです" ]]
  [[ "$(request_system)" == *"Change nothing else"* ]]
  [[ "$(request_system)" != *"Style guide"* ]]
}

# --diagram: the answer is an SVG for the popup to show and copy as an image.

@test "--diagram asks for one SVG and leaves the clipboard to the popup" {
  STUB_TEXT='<svg width="480"><rect/></svg>' run python3 "$SCRIPT" --quiet --diagram "A → B → C"
  [ "$status" -eq 0 ]
  [ "$output" = '<svg width="480"><rect/></svg>' ]
  [[ "$(request_text)" == "Draw this as a diagram."*"A → B → C" ]]
  [[ "$(request_system)" == *"Output only SVG markup"* ]]
  [[ "$(request_system)" == *"No script"* ]]
  [ ! -e "$CLIPBOARD" ]
}

@test "--diagram fails when the answer is not an SVG" {
  STUB_TEXT='Here is your diagram: <svg></svg>' run python3 "$SCRIPT" --quiet --diagram "A → B"
  [ "$status" -eq 1 ]
  [[ "$output" == *"SVG 以外"* ]]
}

@test "--diagram cut short says so, rather than that it was not an SVG" {
  printf 'provider = "openai"\nmodel = "some-model"\n' >"$CONFIG"
  STUB_INCOMPLETE=1 run python3 "$SCRIPT" --quiet --diagram "A → B"
  [ "$status" -eq 1 ]
  [[ "$output" == *"図が長すぎて"* ]]
}

@test "--wait makes the client before the job arrives, then runs the job it finds" {
  python3 "$SCRIPT" --wait "$TMP/job.json" >"$TMP/out" 2>"$TMP/err" &
  for _ in $(seq 50); do [ -e "$REQUEST.key" ] && break; sleep 0.1; done
  # Read before the job goes in, but checked after: a failed check here
  # would leave the waiting script holding the test for JOB_WAIT.
  local made=no sent=no
  [ -e "$REQUEST.key" ] && made=yes
  [ -e "$REQUEST" ] && sent=yes
  # Renamed into place as translate.lua does: a file still being written reads as empty.
  echo '["--quiet", "--summarize", "--clipboard"]' >"$TMP/job.json.part"
  mv "$TMP/job.json.part" "$TMP/job.json"
  wait $!
  [ "$made" = yes ]
  [ "$sent" = no ]
  [ "$(cat "$TMP/out")" = "TRANSLATED" ]
  [[ "$(request_text)" == "Summarize this."*"clipboard text" ]]
  [ ! -e "$TMP/job.json" ]
}

@test "--wait sends nothing when no job comes in time" {
  cp "$SCRIPT" "$TMP/translate.py"
  # perl, not sed -i: BSD sed on a Mac takes the script for a backup suffix.
  perl -pi -e 's/^JOB_WAIT = .*/JOB_WAIT = 0.2/' "$TMP/translate.py"
  run python3 "$TMP/translate.py" --wait "$TMP/never.json"
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  [ ! -e "$REQUEST" ]
}

@test "--timing says when the first words came, after the answer" {
  run python3 "$SCRIPT" --quiet --timing "hello"
  [ "$status" -eq 0 ]
  [[ "$output" == "TRANSLATED"*"最初の文字 "*"s / 全体 "*"claude-opus-5-5"* ]]
}

@test "a job given Haiku in the config asks for no thinking and no fallback; the others keep theirs" {
  printf '[models]\nproofread = "claude-haiku-5-5"\n' >"$CONFIG"
  run python3 "$SCRIPT" --quiet --proofread "hello"
  [ "$status" -eq 0 ]
  [ "$(request_field model)" = "claude-haiku-5-5" ]
  [ "$(request_field thinking)" = "{'type': 'disabled'}" ]
  [ "$(request_field fallbacks)" = "None" ]
  run python3 "$SCRIPT" --quiet "hello"
  [ "$(request_field model)" = "claude-opus-5-5" ]
  [ "$(request_field thinking)" = "None" ]
  [ "$(request_field fallbacks)" = "default" ]
}

@test "a summary goes to Haiku unless the config names a model" {
  run python3 "$SCRIPT" --quiet --summarize "hello"
  [ "$status" -eq 0 ]
  [ "$(request_field model)" = "claude-haiku-5-5" ]
  printf 'model = "claude-opus-5-5"\n' >"$CONFIG"
  run python3 "$SCRIPT" --quiet --summarize "hello"
  [ "$(request_field model)" = "claude-opus-5-5" ]
}

@test "an answer from a job's faster model says so on stderr, and --best asks the default model" {
  run --separate-stderr python3 "$SCRIPT" --quiet --summarize "hello"
  [ "$status" -eq 0 ]
  [ "$output" = "TRANSLATED" ]
  [ "$stderr" = "@fast-model claude-haiku-5-5" ]
  run --separate-stderr python3 "$SCRIPT" --quiet --summarize --best "hello"
  [ "$status" -eq 0 ]
  [ "$(request_field model)" = "claude-opus-5-5" ]
  [ "$stderr" = "" ]
}

@test "the config's [models] counts as a faster model too" {
  printf '[models]\nproofread = "claude-haiku-5-5"\n' >"$CONFIG"
  run --separate-stderr python3 "$SCRIPT" --quiet --proofread "hello"
  [ "$status" -eq 0 ]
  [ "$stderr" = "@fast-model claude-haiku-5-5" ]
}

@test "the default model's answer says nothing about a faster one" {
  run --separate-stderr python3 "$SCRIPT" --quiet "hello"
  [ "$status" -eq 0 ]
  [ "$stderr" = "" ]
}

# Edits to a rewrite: what the user changed in the popup before copying it is
# kept on the machine, and the latest few go back in as examples.

mode_of() {
  python3 -c 'import os, sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777))' "$1"
}

# record_edit NOTES DRAFT FINAL: one logged edit, as the popup would leave it.
record_edit() {
  printf '{"notes": "%s", "draft": "%s"}' "$1" "$2" >"$LAST_REWRITE"
  printf '%s' "$3" | python3 "$SCRIPT" --record-edit
}

@test "--rewrite leaves its notes and draft for --record-edit, readable only by the user" {
  run python3 "$SCRIPT" --quiet --rewrite "明日 MTG 16時"
  [ "$status" -eq 0 ]
  python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
assert d == {"notes": "明日 MTG 16時", "draft": "TRANSLATED"}, d
' "$LAST_REWRITE"
  [ "$(mode_of "$LAST_REWRITE")" = 0o600 ]
}

@test "--record-edit logs notes, draft and the edited text, readable only by the user" {
  python3 "$SCRIPT" --quiet --rewrite "明日 MTG 16時"
  run bash -c 'printf "・明日の定例は16時からです" | python3 "$0" --record-edit' "$SCRIPT"
  [ "$status" -eq 0 ]
  python3 -c '
import json, sys
lines = open(sys.argv[1]).read().splitlines()
want = [{"notes": "明日 MTG 16時", "draft": "TRANSLATED", "final": "・明日の定例は16時からです"}]
assert [json.loads(l) for l in lines] == want, lines
' "$EDITS"
  [ "$(mode_of "$EDITS")" = 0o600 ]
}

@test "--record-edit logs nothing when the draft went out unchanged" {
  python3 "$SCRIPT" --quiet --rewrite "hello"
  run bash -c 'printf "TRANSLATED\n" | python3 "$0" --record-edit' "$SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -e "$EDITS" ]
}

@test "--record-edit with no rewrite before it logs nothing" {
  run bash -c 'printf "edited" | python3 "$0" --record-edit' "$SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -e "$EDITS" ]
}

@test "--rewrite shows the latest five edits as examples, and none for a translation or a reply" {
  for i in 1 2 3 4 5 6 7; do record_edit "notes$i" "draft$i" "final$i"; done
  run python3 "$SCRIPT" --quiet --rewrite "hello"
  [ "$status" -eq 0 ]
  [[ "$(request_system)" == *"final3"*"final7"* ]]
  [[ "$(request_system)" != *"final2"* ]]
  run python3 "$SCRIPT" --quiet "hello"
  [[ "$(request_system)" != *"final7"* ]]
  echo "Plain." >"$STYLE"
  run python3 "$SCRIPT" --quiet --reply "hello"
  [[ "$(request_system)" != *"final7"* ]]
}

# The popup's settings form. A Keychain that holds what `security -i` was
# given, per account, and logs every argv, so a test can see the key never
# went there.
stateful_keychain() {
  cat >"$TMP/bin/security" <<'EOF'
#!/bin/sh
echo "$*" >>"$TMP/security-argv"
if [ "$1" = -i ]; then
  cat >"$TMP/security-stdin"
  account=$(sed -n 's/.* -a \([a-z]*\) .*/\1/p' "$TMP/security-stdin")
  sed -n 's/.* -w "\(.*\)"$/\1/p' "$TMP/security-stdin" >"$TMP/stored-$account"
  exit 0
fi
account=none show=
while [ $# -gt 0 ]; do
  [ "$1" = "-a" ] && account="$2"
  [ "$1" = "-w" ] && show=1
  shift
done
[ -e "$TMP/stored-$account" ] || exit 44
[ -z "$show" ] || cat "$TMP/stored-$account"
EOF
  export TMP
}

save_settings() {
  printf '%s' "$1" | python3 "$SCRIPT" --save-settings
}

@test "running translate.py writes no __pycache__ beside it, which would reload Hammerspoon" {
  stateful_keychain
  mkdir "$TMP/copy"
  cp "$REPO_ROOT"/hammerspoon/translate.py "$REPO_ROOT"/hammerspoon/translate_os.py "$TMP/copy/"
  run env -u PYTHONDONTWRITEBYTECODE -u PYTHONPYCACHEPREFIX python3 "$TMP/copy/translate.py" --settings
  [ "$status" -eq 0 ]
  [ ! -e "$TMP/copy/__pycache__" ]
}

@test "--settings shows the config and which keys are stored, never a key" {
  stateful_keychain
  touch "$TMP/stored-openai"
  printf 'provider = "openai"\nbase_url = "https://llm.example/v1"\nmodel = "m1"\n' >"$CONFIG"
  run python3 "$SCRIPT" --settings
  [ "$status" -eq 0 ]
  local shown
  shown=$(printf '%s' "$output" | python3 -c 'import json, sys; d = json.load(sys.stdin)
print(d["provider"], d["base_url"], d["model"], d["keys"]["openai"], d["keys"]["anthropic"])')
  [ "$shown" = "openai https://llm.example/v1 m1 True False" ]
}

@test "--settings says whether the ant sign-in stands in for a missing key" {
  stateful_keychain
  run python3 "$SCRIPT" --settings
  [ "$(printf '%s' "$output" | python3 -c 'import json, sys; print(json.load(sys.stdin)["signed_in"])')" = False ]
  signed_in
  run python3 "$SCRIPT" --settings
  [ "$(printf '%s' "$output" | python3 -c 'import json, sys; print(json.load(sys.stdin)["signed_in"])')" = True ]
}

@test "--save-settings without a key is fine when signed in with ant, but not for a custom endpoint" {
  stateful_keychain
  run save_settings '{"provider":"anthropic","base_url":"","model":"m1","key":""}'
  [ "$status" -eq 1 ]
  signed_in
  run save_settings '{"provider":"anthropic","base_url":"","model":"m1","key":""}'
  [ "$status" -eq 0 ]
  grep -q '^model = "m1"' "$CONFIG"
  : >"$CONFIG"
  run save_settings '{"provider":"anthropic","base_url":"https://llm.example/v1","model":"","key":""}'
  [ "$status" -eq 1 ]
}

@test "--save-settings back to the default endpoint needs no key when signed in with ant" {
  stateful_keychain
  signed_in
  printf 'base_url = "https://llm.example/v1"\n' >"$CONFIG"
  run save_settings '{"provider":"anthropic","base_url":"","model":"","key":""}'
  [ "$status" -eq 0 ]
  ! grep -q base_url "$CONFIG"
}

@test "--save-settings switches to the ant sign-in with a key still stored, at the default endpoint only" {
  stateful_keychain
  touch "$TMP/stored-anthropic"
  run save_settings '{"provider":"anthropic","base_url":"","model":"","key":"","auth":"sign-in"}'
  [ "$status" -eq 0 ]
  grep -q '^auth = "sign-in"' "$CONFIG"
  run python3 "$SCRIPT" --settings
  [ "$(printf '%s' "$output" | python3 -c 'import json, sys; print(json.load(sys.stdin)["auth"])')" = sign-in ]
  run save_settings '{"provider":"anthropic","base_url":"","model":"","key":"","auth":""}'
  [ "$status" -eq 0 ]
  ! grep -q '^auth' "$CONFIG"
  run save_settings '{"provider":"anthropic","base_url":"https://llm.example/v1","key":"sk-new","auth":"sign-in"}'
  [ "$status" -eq 1 ]
}

@test "--save-settings never moves a stored key to the default endpoint on the strength of an ant sign-in" {
  stateful_keychain
  touch "$TMP/stored-anthropic"
  signed_in
  printf 'base_url = "https://llm.example/v1"\n' >"$CONFIG"
  run save_settings '{"provider":"anthropic","base_url":"","model":"","key":""}'
  [ "$status" -eq 1 ]
  grep -q base_url "$CONFIG"
}

@test "--settings names the environment variables that decide the model or the endpoint, and only those set" {
  run env -u OPENAI_BASE_URL DESKTOP_TRANSLATE_MODEL=m-env ANTHROPIC_BASE_URL=https://env.example \
    UNRELATED=x python3 "$SCRIPT" --settings
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | python3 -c 'import json, sys; print(json.dumps(json.load(sys.stdin)["env"]))')" \
    = '{"DESKTOP_TRANSLATE_MODEL": "m-env", "ANTHROPIC_BASE_URL": "https://env.example"}' ]
}

@test "--save-settings with only a key stores it on stdin, not argv, and writes no config" {
  stateful_keychain
  run save_settings '{"provider":"anthropic","base_url":"","model":"","key":"sk-secret_1"}'
  [ "$status" -eq 0 ]
  grep -q 'add-generic-password -U -s desktop-translate -a anthropic -w "sk-secret_1"' "$TMP/security-stdin"
  ! grep -q sk-secret "$TMP/security-argv"
  [ "$(cat "$CONFIG")" = "" ]
}

@test "--save-settings sets the top-level keys and keeps [models] and comments" {
  stateful_keychain
  printf '# mine\nmodel = "old"\nreasoning_effort = "low"\n\n[models]\nsummarize = "fast"\n' >"$CONFIG"
  run save_settings '{"provider":"openai","base_url":"https://llm.example/v1","model":"gpt-x","key":"tok"}'
  [ "$status" -eq 0 ]
  [ "$(cat "$CONFIG")" = "$(printf '%s\n' '# mine' 'model = "gpt-x"' 'reasoning_effort = "low"' \
    'provider = "openai"' 'base_url = "https://llm.example/v1"' '' '[models]' 'summarize = "fast"')" ]
  [ "$(python3 -c 'import os,sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777))' "$CONFIG")" = 0o600 ]
  python3 "$SCRIPT" --quiet "hello"
  [ "$(cat "$REQUEST.base")" = "https://llm.example/v1" ]
  [ "$(cat "$REQUEST.key")" = tok ]
}

@test "--save-settings with empty fields goes back to the defaults and keeps the stored key" {
  stateful_keychain
  echo old-key >"$TMP/stored-anthropic"
  printf 'model = "m1"\n' >"$CONFIG"
  run save_settings '{"provider":"anthropic","base_url":"","model":"","key":""}'
  [ "$status" -eq 0 ]
  [ "$(cat "$CONFIG")" = "" ]
  [ ! -e "$TMP/security-stdin" ]
}

@test "--save-settings refuses what would not work, and changes nothing" {
  stateful_keychain
  printf 'model = "keep"\n' >"$CONFIG"
  run save_settings '{"provider":"anthropic","base_url":"","model":"","key":""}'
  [ "$status" -eq 1 ]
  [[ "$output" == *"PAT を入れてください"* ]]
  run save_settings '{"provider":"openai","base_url":"","model":"","key":"tok"}'
  [[ "$output" == *"モデル名が要ります"* ]]
  local url
  for url in llm.example http://llm.example/v1 https:// ftp://llm.example; do
    run save_settings '{"provider":"anthropic","base_url":"'"$url"'","model":"","key":"tok"}'
    [[ "$output" == *"https://"* ]] || { echo "$url: $output"; return 1; }
  done
  local key
  for key in 'to\" k' 'a\\b' 'a;b' "a'b" 'a[b' 'ａ'; do
    run save_settings '{"provider":"anthropic","base_url":"","model":"","key":"'"$key"'"}'
    [[ "$output" == *"使えない文字"* ]] || { echo "$key: $output"; return 1; }
  done
  run save_settings 'not json'
  [ "$status" -eq 1 ]
  [[ "$output" == "設定を読めません"* ]]
  [ "$(cat "$CONFIG")" = 'model = "keep"' ]
  [ ! -e "$TMP/security-stdin" ]
}

@test "--save-settings takes a plain-http endpoint on this machine only, and a key of the usual characters" {
  stateful_keychain
  run save_settings '{"provider":"anthropic","base_url":"http://localhost:8080/v1","model":"","key":"sk-ant_A9.~+/=:"}'
  [ "$status" -eq 0 ]
  [ "$(cat "$TMP/stored-anthropic")" = "sk-ant_A9.~+/=:" ]
}

@test "--save-settings moving the API or the endpoint needs the key typed again" {
  stateful_keychain
  echo old-key >"$TMP/stored-anthropic"
  echo old-key >"$TMP/stored-openai"
  printf 'base_url = "https://llm.example/v1"\n' >"$CONFIG"
  run save_settings '{"provider":"anthropic","base_url":"https://elsewhere.example","model":"","key":""}'
  [ "$status" -eq 1 ]
  [[ "$output" == *"PAT も入れ直して"* ]]
  run save_settings '{"provider":"openai","base_url":"https://llm.example/v1","model":"m","key":""}'
  [[ "$output" == *"PAT も入れ直して"* ]]
  [ "$(cat "$CONFIG")" = 'base_url = "https://llm.example/v1"' ]
  run save_settings '{"provider":"anthropic","base_url":"https://llm.example/v1","model":"m","key":""}'
  [ "$status" -eq 0 ]
}

@test "--save-settings finds a quoted key and keeps the comment after its value" {
  stateful_keychain
  echo old-key >"$TMP/stored-anthropic"
  printf '"model" = "old"  # for work\n' >"$CONFIG"
  run save_settings '{"provider":"anthropic","base_url":"","model":"new","key":""}'
  [ "$status" -eq 0 ]
  [ "$(cat "$CONFIG")" = 'model = "new"  # for work' ]
}

@test "--settings shows an endpoint variable without its user:password" {
  printf 'not = [toml\n' >"$CONFIG"
  run env ANTHROPIC_BASE_URL=https://me:secret@env.example/v1 python3 "$SCRIPT" --settings
  [ "$status" -eq 0 ]
  [[ "$output" == *'"ANTHROPIC_BASE_URL": "https://env.example/v1"'* ]]
  [[ "$output" != *secret* ]]
}

@test "--save-settings fails when the Keychain did not take the key" {
  stateful_keychain
  printf '#!/bin/sh\necho "$*" >>"$TMP/security-argv"\nexit 1\n' >"$TMP/bin/security"
  run save_settings '{"provider":"anthropic","base_url":"","model":"","key":"tok"}'
  [ "$status" -eq 1 ]
  [[ "$output" == *"Keychain に保存できませんでした"* ]]
}

@test "--save-settings fails when the Keychain kept the old key instead of the new one" {
  stateful_keychain
  echo old-key >"$TMP/stored-anthropic"
  # security -i that runs nothing, as a line it cannot parse would.
  sed -i.bak 's/^  sed -n .* -w .*$/  :/' "$TMP/bin/security"
  run save_settings '{"provider":"anthropic","base_url":"","model":"","key":"new-key"}'
  [ "$status" -eq 1 ]
  [[ "$output" == *"Keychain に保存できませんでした"* ]]
  [ "$(cat "$TMP/stored-anthropic")" = old-key ]
}

@test "another own language: the model is told which way, and a summary is written in it" {
  echo 'language = "ko"' >"$CONFIG"
  run python3 "$SCRIPT" --quiet "The quick brown fox"
  [ "$status" -eq 0 ]
  local rule="If it is mostly Korean, translate into English; otherwise translate into Korean."
  [[ "$(request_text)" == "Translate the following. $rule"* ]]
  run python3 "$SCRIPT" --quiet --summarize "A long English thread"
  [[ "$(request_system)" == *"in Korean"* ]]
  [[ "$(request_system)" != *"in Japanese"* ]]
}

@test "English as the own language turns it into Japanese, and an image says so in English" {
  echo 'language = "en"' >"$CONFIG"
  printf '\x89PNG fake' >"$TMP/shot.png"
  run python3 "$SCRIPT" --quiet --image "$TMP/shot.png"
  [ "$status" -eq 0 ]
  local rule="If it is mostly English, translate into Japanese; otherwise translate into English."
  [ "$(request_text)" = "Translate the text in this image. $rule If there is no text, say so in English." ]
}

@test "an image under another own language goes to English when in it, and says no text in it" {
  echo 'language = "ko"' >"$CONFIG"
  printf '\x89PNG fake' >"$TMP/shot.png"
  run python3 "$SCRIPT" --quiet --image "$TMP/shot.png"
  [ "$status" -eq 0 ]
  local rule="If it is mostly Korean, translate into English; otherwise translate into Korean."
  [ "$(request_text)" = "Translate the text in this image. $rule If there is no text, say so in Korean." ]
}

@test "--settings tells the form where each own language's text goes, as instruction() does" {
  run python3 "$SCRIPT" --settings
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | python3 -c 'import json, sys
for code, _, other in json.load(sys.stdin)["languages"]:
    if code in ("ja", "en", "zh-TW"): print(code, other)')" = "$(printf 'ja English\nen 日本語\nzh-TW English')" ]
}

@test "--to still fixes the target, whatever the own language" {
  echo 'language = "ko"' >"$CONFIG"
  run python3 "$SCRIPT" --quiet --to fr "hello"
  [ "$status" -eq 0 ]
  [[ "$(request_text)" == "Translate the following into French."* ]]
}

@test "a language the config cannot name is refused before anything is sent, and the form still opens" {
  local value
  for value in '"xx"' '["ko"]' '{ code = "ko" }' 1; do
    echo "language = $value" >"$CONFIG"
    rm -f "$REQUEST"
    run python3 "$SCRIPT" --quiet "hello"
    [ "$status" -eq 1 ] || { echo "$value: $output"; return 1; }
    [[ "$output" == *"language は"* ]] || { echo "$value: $output"; return 1; }
    [ ! -e "$REQUEST" ]
    run python3 "$SCRIPT" --settings
    [ "$status" -eq 0 ]
    [[ "$output" == *'"language": ""'* ]] || { echo "$value: $output"; return 1; }
  done
}

@test "--save-settings keeps a chosen language, and Japanese as the default it is" {
  stateful_keychain
  echo old-key >"$TMP/stored-anthropic"
  run save_settings '{"language":"ko","provider":"anthropic","base_url":"","model":"","key":""}'
  [ "$status" -eq 0 ]
  [ "$(cat "$CONFIG")" = 'language = "ko"' ]
  run python3 "$SCRIPT" --settings
  [ "$(printf '%s' "$output" | python3 -c 'import json, sys; d = json.load(sys.stdin)
print(d["language"], *d["languages"][0][:2])')" = "ko ja 日本語" ]
  run save_settings '{"language":"ja","provider":"anthropic","base_url":"","model":"","key":""}'
  [ "$(cat "$CONFIG")" = "" ]
  run save_settings '{"language":"xx","provider":"anthropic","base_url":"","model":"","key":""}'
  [ "$status" -eq 1 ]
  [[ "$output" == *"言語は"* ]]
}

# The form's sign-in button. `ant auth login`, stubbed: it logs its argv and,
# unless STUB_ANT_FAIL is set, leaves the profile a real sign-in would.
stub_ant() {
  local dir="${1:-$TMP/bin}"
  mkdir -p "$dir"
  cat >"$dir/ant" <<'STUB'
#!/bin/sh
echo "$*" >>"$TMP/ant-argv"
if [ -n "$STUB_ANT_FAIL" ]; then echo "error: $STUB_ANT_FAIL" >&2; exit 1; fi
echo "token-like output"
mkdir -p "$ANT_DIR/configs"
printf '{"authentication": {"type": "user_oauth"}}' >"$ANT_DIR/configs/work.json"
STUB
  chmod +x "$dir/ant"
  # The tests that narrow PATH to $TMP/bin keep out a Linux runner's
  # /usr/bin/ant (Apache Ant); the stub still needs mkdir.
  ln -sf "$(command -v mkdir)" "$TMP/bin/mkdir"
  export TMP STUB_SIGNED_IN=work
}

@test "--sign-in runs ant auth login and says so once the sign-in is there" {
  stateful_keychain
  stub_ant
  run python3 "$SCRIPT" --sign-in
  [ "$status" -eq 0 ]
  [ "$(cat "$TMP/ant-argv")" = "auth login" ]
  [[ "$output" == *"サインインしました"* ]]
  [[ "$output" != *"token-like"* ]]
}

@test "--sign-in finds ant where Homebrew puts it, with launchd's PATH" {
  stateful_keychain
  stub_ant "$TMP/brew"
  run env PATH="$TMP/bin" DESKTOP_TRANSLATE_ANT_DIRS="$TMP/brew" \
    "$(command -v python3)" "$SCRIPT" --sign-in
  [ "$status" -eq 0 ]
  [ -e "$TMP/ant-argv" ]
}

@test "--sign-in fails with ant's own reason, and when ant exits 0 without a sign-in" {
  stateful_keychain
  stub_ant
  STUB_ANT_FAIL="callback timed out" run python3 "$SCRIPT" --sign-in
  [ "$status" -eq 1 ]
  [[ "$output" == *"callback timed out"* ]]
  printf '#!/bin/sh\nexit 0\n' >|"$TMP/bin/ant"
  run python3 "$SCRIPT" --sign-in
  [ "$status" -eq 1 ]
}

@test "--sign-in is refused where the sign-in would not be used, before ant runs" {
  stateful_keychain
  stub_ant
  printf 'base_url = "https://llm.example/v1"\n' >"$CONFIG"
  run python3 "$SCRIPT" --sign-in
  [ "$status" -eq 1 ]
  [ ! -e "$TMP/ant-argv" ]
}

@test "--sign-in with a key in the Keychain says the key still wins, and how to switch" {
  stateful_keychain
  touch "$TMP/stored-anthropic"
  stub_ant
  run python3 "$SCRIPT" --sign-in
  [ "$status" -eq 0 ]
  [[ "$output" == *"認証を OAuth にして保存"* ]]
}

@test "--sign-in stopped while it waits on the browser stops ant too" {
  stateful_keychain
  printf '#!/bin/sh\necho $$ >"$TMP/ant-pid"\nexec sleep 30\n' >"$TMP/bin/ant"
  chmod +x "$TMP/bin/ant"
  python3 "$SCRIPT" --sign-in 2>/dev/null &
  local script=$! tries=0
  while [ ! -s "$TMP/ant-pid" ] && [ $((tries += 1)) -lt 100 ]; do sleep 0.05; done
  [ -s "$TMP/ant-pid" ] || { kill "$script"; false; }
  kill -TERM "$script"
  wait "$script" || true
  tries=0
  while kill -0 "$(cat "$TMP/ant-pid")" 2>/dev/null && [ $((tries += 1)) -lt 40 ]; do sleep 0.05; done
  ! kill -0 "$(cat "$TMP/ant-pid")" 2>/dev/null
}

@test "--sign-in never runs an ant in the current directory, even with an empty PATH entry" {
  stateful_keychain
  stub_ant "$TMP/here"
  cd "$TMP/here"
  run env PATH="$TMP/bin::" DESKTOP_TRANSLATE_ANT_DIRS="$TMP/none" \
    "$(command -v python3)" "$SCRIPT" --sign-in
  [ "$status" -eq 1 ]
  [ ! -e "$TMP/ant-argv" ]
}

@test "--sign-in without ant says how to get it" {
  stateful_keychain
  run env PATH="$TMP/bin" DESKTOP_TRANSLATE_ANT_DIRS="$TMP/none" \
    "$(command -v python3)" "$SCRIPT" --sign-in
  [ "$status" -eq 1 ]
  [[ "$output" == *"brew install"* ]]
}

@test "--save-key uses stdin only and validates the key before calling security" {
  stateful_keychain
  run python3 "$SCRIPT" --save-key openai <<<"sk-test"
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  [ "$(cat "$TMP/stored-openai")" = sk-test ]
  ! grep -q sk-test "$TMP/security-argv"
  run python3 "$SCRIPT" --save-key openai extra <<<"other"
  [ "$status" -ne 0 ]
  run python3 "$SCRIPT" --save-key openai <<<'bad"key'
  [ "$status" -ne 0 ]
  [ "$(cat "$TMP/stored-openai")" = sk-test ]
}

@test "Windows stores provider keys in keyring and private files under LocalAppData" {
  LOCALAPPDATA="$TMP/local" python3 - <<'PY'
import io, os, sys, types
from pathlib import Path
from unittest.mock import patch
keys = {}
sys.modules["keyring"] = types.SimpleNamespace(
    set_password=lambda service, account, key: keys.update({(service, account): key}),
    get_password=lambda service, account: keys.get((service, account)))
import shutil, subprocess, tempfile
with patch.object(sys, "platform", "win32"):
    import translate_os
import translate
with patch.object(sys, "argv", ["translate.py", "--save-key", "anthropic"]), \
     patch.object(sys, "stdin", io.StringIO("sk-test\n")):
    translate.main()
assert keys == {("desktop-translate", "anthropic"): "sk-test"}
assert translate.api_key("anthropic") == "sk-test"
assert translate.current_settings()["keys"] == {"anthropic": True, "openai": False}
with patch.object(os, "fchmod", side_effect=AssertionError):
    translate.save_settings({"model": "custom"})
config = Path(os.environ["LOCALAPPDATA"], "desktop-translate", "config.toml")
assert "custom" in config.read_text()
PY
}

@test "Windows reads clipboard text and images and leaves dialogs and errors to the host" {
  LOCALAPPDATA="$TMP/local" python3 - <<'PY'
import sys
from pathlib import Path
from unittest.mock import patch
import shutil, subprocess, tempfile
with patch.object(sys, "platform", "win32"):
    import translate_os as desktop

def clipboard(argv, **kwargs):
    assert argv[0] == "powershell.exe"
    if "GetImage" in argv[-1]:
        Path(kwargs["input"]).write_bytes(b"png")
    return type("Result", (), {"stdout": "日本語"})

with patch("subprocess.run", side_effect=clipboard) as call:
    assert desktop.paste() == "日本語"
    assert "GetText" in call.call_args.args[0][-1]
    desktop.show("翻訳", False, "title")
    assert "SetText" in call.call_args.args[0][-1]
    assert call.call_args.kwargs["input"] == "翻訳"
    desktop.notify("error")
    path = desktop.screenshot()
    try:
        assert path.read_bytes() == b"png"
    finally:
        path.unlink()
    assert call.call_count == 3
PY
}

@test "closing a popup stops its translation but replacement and sign-in survive" {
  cd "$REPO_ROOT" || exit 1
  luajit - <<'LUA'
local root = "."
dofile(root .. "/test/fixtures/hs_stub.lua")
hs.configdir = root .. "/hammerspoon"
dofile(hs.configdir .. "/translate.lua")
local function running() return true end
stub.hotkeys["ctrl+cmd+shift+d"]()
stub.tick()
local view = stub.popups[1]
local first = stub.tasks[1]
first.isRunning = running
view:post({ signIn = true })
local login = stub.tasks[2]
login.isRunning = running
view:post({ close = true })
assert(first.terminated and not login.terminated)
assert(first.stream(first, "late", "") == false)

-- Screen capture opens its popup only after the new task has started.
stub.hotkeys["ctrl+cmd+shift+d"]()
stub.tick()
hs.screenRecordingState = function() return true end
stub.hotkeys["ctrl+cmd+shift+l"]()
local screen = stub.tasks[#stub.tasks]
screen.isRunning = running
assert(screen.stream(screen, "words", ""))
assert(#stub.popups == 3 and not screen.terminated)
stub.taps[#stub.taps].fn({ getKeyCode = function() return hs.keycodes.map.escape end })
assert(screen.terminated and not login.terminated)
assert(screen.stream(screen, "late", "") == false)
LUA
}
