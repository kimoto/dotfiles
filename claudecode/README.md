# Claude Code user configuration

What `bin/mklink.sh` (and `bin/link_claude_dir.sh` in a container) links into
`~/.claude`. The directory is not named `claude/`: that is too close to this
repo's own `.claude/`, and with `core.excludesfile = ~/.gitignore` a `claude/*`
ignore rule would apply in every repo on the machine.

## What goes where

- `rules/` — linked as `~/.claude/rules/dotfiles`. Every `.md` under
  `~/.claude/rules/` loads into every session on the machine, so a rule costs
  every session. A rule belongs here when it holds on every machine regardless
  of what is being built: a standing judgement short enough that
  always loading it costs nothing. No frontmatter needed; add `paths:` only to
  scope a rule to matching files. ⚠️ Rules are acted on by the session that
  reads them; guidance for the person supervising it costs every session and
  moves none — that goes to the person, or to an issue, never here.
  Machine-specific rules go in another repo's own `~/.claude/rules/` entry
  (the directory is a conf.d), project-specific ones in that project's
  `CLAUDE.md`. `.gitignore` allow-lists each file so a rule another repo links
  in can never be committed here by accident.
- `skills/` — linked one by one as `~/.claude/skills/<name>`. A skill costs only
  the session that invokes it, so anything procedural belongs here rather than
  in `rules/`. Written in Japanese, against the language rule in `AGENTS.md`:
  the `description` is matched against requests that arrive in Japanese, and a
  skill is also read by the person deciding whether it says the right thing.
  A name starts with the environment it needs when it works nowhere else
  (`project-` for a Claude Projects chat), so the slash menu says where it
  can run before its description is read; the rest carry no prefix.
  A skill holds steps, not the story of how they came about, and names no
  particular person or repo: a repo's `## Scouts` section supplies those.
- `agents/` — subagents, linked one by one as `~/.claude/agents/<name>.md`
  by the same rule as skills. One earns a file here when a separate context
  buys something a skill cannot: a narrower tool set. `untrusted-reader`
  reads what someone else wrote (upstream code, issue bodies, fetched pages)
  with Read/Grep/Glob only, so text planted in it can sway the answer that
  comes back but cannot write or run anything. ⚠️ Adding a write, network or
  shell tool to such an agent undoes the point.
  ⚠️ In a cloud session a subagent has no Agent tool, so one subagent cannot
  start the reviewers; the main session starts them all.
  Reading the open web is not
  an agent here: a subagent is handed bits of the conversation, and only its
  instructions would stop it sending them on. The `web-reader` skill starts a
  separate process that is given the question and nothing else
  (`bin/web_reader.sh`).
- Hooks — the text a hook injects names the rule it enforces rather than
  restating it, so the wording lives only in `rules/`. A global hook is
  registered twice: by a `bin/install_claude_*.sh` installer on a workstation,
  and in `settings-cloud.json` for a container.
- `rules-workstation/` — linked as `~/.claude/rules/dotfiles-workstation` only
  by `mklink.sh`: the quirks mklink itself creates (shadowed commands, zsh
  options that change redirects). A container never runs mklink, so it never
  pays for rules that are false there.
- `rules-cloud/` — linked as `~/.claude/rules/dotfiles-cloud` only by
  `link_claude_dir.sh --cloud`. It says what a container lacks, so every line
  is false on a workstation; `mklink.sh` removes the link.
- `settings-cloud.json` — `~/.claude/settings.json` for a cloud session,
  whichever repo it opened. Its `ask` rules on the rule files are the gate for
  unattended routines: a rule edit must stop at a prompt nobody answers there,
  while a person in a web session just approves it. ⚠️ Not a wall: a Bash write
  does not match an `Edit(...)` rule. Its `SessionStart` hook runs
  `bin/refresh_cloud_session.sh` (fast-forward, then `link_claude_dir.sh
  --cloud`), because a cloud environment restores the setup script's result
  from a cache and would otherwise read stale rules and never see a skill added
  since. ⚠️ The cache holds the hook text too, so the hook only names that
  script; a change to the hook text itself waits for the cache to be rebuilt.
  ⚠️ `claude plugin` and `/config` write through the link and reorder this
  tracked file; `git checkout` it afterwards.
  The `cloud-refresh` skill runs the same script mid-session and re-reads the
  rules it reports changed since the session started (Claude Code reloads
  settings on its own). Its
  `UserPromptSubmit` hooks are the context notice `mkworld.sh` registers on a
  workstation (`bin/claude_context_check.sh`), reached through the same link
  because a container never runs `mkworld.sh`, and the mark of which prompts
  are a person's turn (`bin/claude_prompt_origin.sh`), cloud-only because
  wakes from a claude.ai project reach only cloud sessions. Its `PreToolUse` hook is
  the gitleaks commit scan `install_claude_secret_scan_hook.sh` registers on a
  workstation, so a cloud session on any repo gets it too (with the check at
  session start that it works, `bin/claude_secret_scan_check.sh`), beside the
  privacy review of public-repo writes the same installer registers
  (`bin/claude_public_privacy_check.sh`); commits and pushes get that review
  from git itself, through `.gitconfig`'s `bin/git_hook_claude_privacy.sh`,
  and the Claude Code hook only steps in when git will not. Its `PostToolUse`
  hook is the after-push PR description reminder, which after `gh pr create`
  also has the agent start `bin/watch_pr.sh`
  (`bin/claude_pr_description_reminder.sh`), which `install_claude_pr_hooks.sh`
  registers on a workstation the same way, together with the `Stop` hook that
  holds a turn once when a PR the session opened has no auto-merge
  (`bin/claude_auto_merge_check.sh`). The review gate
  (`bin/claude_review_gate.sh`, registered by `install_claude_review_gate.sh`)
  holds back the first PR create on a branch, so its title and body are
  checked against the rules; what a push carries is the agent's own reread
  (`rules/git.md`).
  A cloud-only `Stop` hook (`bin/claude_block_report.sh`) sends the telemetry
  receiver what came of each call a hook or auto mode refused;
  `bin/claude_block_outcomes.sh` counts the same from transcripts on disk.
  A cloud-only `PreToolUse` hook stops a `send_later` check-in set more than
  an hour ahead from a long session, whose wake would rewrite the whole
  context into the expired prompt cache, and points at a one-shot task in a
  fresh session instead (`bin/claude_send_later_gate.sh`).
  Another lets a hand-written D1 query through only when it names one table
  once, its plan was looked at first and seeks an index, and the session is
  under its share of the day's free rows
  (`bin/claude_d1_query_gate.sh`).
  Another stops a decision card once when the same session put one up in the
  last half hour, so one question is not asked in several rewordings; the same
  call sent again goes through (`bin/claude_card_pace.sh`).
  It sets no idle compaction: the cloud host ends an idle session's process
  after about 5 minutes, and even told to compact after 3
  (`CLAUDE_CODE_IDLE_THRESHOLD_MINUTES`, a name found only in the binary) no
  cloud session compacted while idle, so the stopped check-ins above are what
  keep a cold wake cheap.
- `claude-hud/config.json` — claude-hud's look. `/claude-hud:configure` edits
  this file, not a copy.
