# Routine PRs: how they get merged

Scheduled agents ("routines", labelled `routine:<name>`) open most PRs here. The
owner reads a PR by its title first and opens the diff only when the title
worries them, so the PR itself has to say what kind of change it is and how
much reading it needs. This note is the source of truth for that; a routine's
own prompt only says "follow `docs/routine-prs.md`".

Every repo a routine works in gets the same label colours, set by
`bin/routine_labels.sh` (the skills run it before labelling), so a routine PR
looks the same wherever it is opened.

## Status

Every PR merges itself once the required checks pass, except `review: required`
and, in a repo with `owner-approval`, the AI account's PRs and `bot/` ones, which
wait for an approval from the owner's account, which the Claude that checked them
gives. Open
it ready for review, not as a draft, and turn on squash auto-merge in the
same step: the required checks are the gate, and the owner does not read it.
Cloud sessions block GitHub GraphQL, so `gh pr merge --auto` fails there; use
the GitHub MCP `enable_pr_auto_merge` or the REST route
`PUT repos/<owner>/<repo>/pulls/<n>/ccr/auto_merge` instead.

⚠️ Do not turn a draft ready and arm auto-merge at once. A required job
skipped while the PR was a draft counts as passed, so the PR can merge before
the new run starts. Arm it only once that run shows up.

Never arm auto-merge, at any review level, on a PR that publishes material from a
private source to a public site. Publishing cannot be undone.

Other repos set their own bar: where a repo's own instructions say how its
PRs merge, or forbid auto-merge for some of them, those win over this note.

The owner chose this on 2026-11-16, after the comment-only trial from
2026-10-31.

## Review levels

Each level names whether the owner has to read the PR before it merges.

**`review: not needed` — merges itself once checks pass**

- Comment- and blank-line-only changes: the diff with comments and blank lines
  stripped is empty.
- Version bumps and pins, when CI including the e2e set is green.
- Refactors whose behaviour snapshot (`bin/behavior_snapshot.sh`) diff is empty
  and whose touched area's e2e checks are green.

Never `review: not needed`, even when the above holds: changes to `.github/workflows/`,
authentication or permissions, hook registration, and security fixes. Those
go to `optional` or `required` by direction (below).

**`review: optional` — merges itself once checks pass; the owner may glance at the title afterwards**

- Adding a test or a check, wording fixes, removing something unused.
- New features (a new tool, binding, or default).
- Security or workflow changes that *tighten*: add a pin, a signature or
  checksum check, a timeout, or remove a permission.

**`review: required` — the owner reads the diff before it merges**

A `review: required` PR carries the unticked box `- [ ] Owner read the diff`. In this
repo the required `require-checklist` status then stays pending, holding the merge, until the
owner ticks it; elsewhere, leave auto-merge off. Security is not reviewed in CI; run review-security locally before
ticking the box.

On these PRs, `claude-review.yml` keeps one summary comment and puts each correctness finding on its line of the diff,
once the owner has set the workload identity federation variables (`ANTHROPIC_FEDERATION_RULE_ID`,
`ANTHROPIC_ORGANIZATION_ID`, `ANTHROPIC_SERVICE_ACCOUNT_ID`, and `ANTHROPIC_WORKSPACE_ID` unless the rule targets one
workspace; no API key is stored). Each finding is `must-fix` or `nit`: while a must-fix finding stands,
`claude-review-gate` is red and the merge waits even after the box is ticked. For two rounds, whoever opened the
PR answers every finding, nits included: a push that fixes it, or a reply on its line saying why not. A round is one
push that fixes findings, whoever makes it; a reply, or a push for another reason, is not one. A finding gets one reply
at most, so replies end too. Before a fixing push, count the rounds so far: after the second, answer no more by a push
or a reply: what is left goes back to the owner, who decides. List it in the PR body right above the `Owner read the
diff` box, under `Left after two review rounds:`, one plain sentence per finding saying what goes wrong, each linked,
must-fix first, and leave the box unticked. Add what later pushes bring to the same list. If a must-fix is left, or a
finding really breaks something, also add the label `needs-human` and leave the PR unmerged: the owner chooses whether
to redo or close it. One exception: a wrong must-fix still holding the gate gets one reply saying why, before the
label. A reply runs the review again with the earlier findings and their replies, and the reviewer drops a finding the
reply settles.
The gate passes on PRs without the box. Each
run is one billed review: opening, each push, reopening, marking ready, a new base, the edit that adds the box, and
each reply to a finding.

- Security or workflow changes that *loosen*: widen a permission, drop a check,
  unpin, add a network fetch.
- Anything the routine itself is unsure about.

**A change to the shared AI rules asks its own question.** The owner ticks a box from the title and body, without
opening the diff, so a PR that touches `claudecode/rules*/` puts the changed wording, who reads it, and the box
`- [ ] Owner agrees to these rule changes` in the body, right after the first line. Print that part with
`./bin/rule_change_ask.sh section` and paste it as is; `require-checklist` fails without it. After a push that changes
the wording, paste it again unticked: a tick covers only the text above it. The level is `review: required`, and
`Owner read the diff` is added only when the PR also touches something else that needs it.

Telling tighten from loosen is a judgement, not a machine check, so the routine
states it, and writes `loosens` whenever it is unsure.

One case is not left to judgement: a PR that changes what agents may do — the
paths listed in `bin/check_review_level.sh` (workflows, agent settings and
hooks, their installers, lefthook) — fails `require-checklist` unless it is
`review: required` with the box. The opener fixes the body, not the check. The
check runs from the base branch, so a PR cannot edit it away for itself.
Renovate's PRs are exempt: they bump workflow pins and cannot carry the box.

### When no Claude review comes back

`claude-review-gate` also stays red on a PR with the box when no review of its latest commit exists: no credit left, a
refusal, a diff over 70 kB, or a PR from a bot or a fork, which the job never reviews. Only those PRs wait; the rest
keep merging themselves. Whoever opened the PR, or the Claude that checks it, then:

1. Has a reviewer that did not write the change read the whole diff: the `review-correctness` agent, or another
   vendor's model. It runs on the subscription, not on API credit.
2. Fixes what it finds, and has the new commit read again.
3. Posts the outcome as a PR review on that commit. The gate reads the first line, and its error message gives that line
   to copy; the lines below name the reviewer and list the findings, because nothing can check that the review took
   place. Correctness only: a security finding goes to the private tracker, never here.

Write the file with an editing tool, not a shell command, so nothing quoted from the diff reaches the shell:

```text
Hand review of <head> onto <merge base> · Correctness: <findings> (must-fix: <left>)
Reviewer: <agent or model>
<one line per finding>
```

```bash
gh api "repos/kimoto/dotfiles/pulls/<n>/reviews" -f event=COMMENT -f commit_id=<head> -F body=@review.md
```

It counts only from an account that can push, only for that diff, and only while no Claude review of it exists. A push
or a new base needs a new one.

## The first line of the body

One short line in plain English, before the template:

```
What changes for you: <one sentence> · [review: <not needed|optional|required>](https://github.com/kimoto/dotfiles/blob/main/docs/routine-prs.md#review-levels) · <feel|speed|safety|plumbing|cleanup>[ · tightens|loosens]
```

- The review level is a link to its definition, so a reader who does not
  know the words is one click from them. Link this file on `main` from any
  repo: the levels are defined here only.

- `feel` — something the owner notices in daily use; `speed` — a measured
  time goes down (give before/after); `safety` — pins and checks; `plumbing` —
  tests, CI, tooling with no visible change; `cleanup` — no behaviour change.
- `tightens`/`loosens` only for security or workflow changes.

## Limits

- Assign every routine PR to `kimoto`.
- At most 5 open `review: required` routine PRs across all repos; PRs that merge
  themselves do not count. A routine that would go over opens nothing and says so in its
  report. More open PRs means less careful review.
- When the owner closes a routine PR unmerged, they leave a one-line reason as
  a comment.

## The decision ledger

The `Decided against` sections of `docs/scouts.md` hold the owner's calls, so
one routine's rejected direction is not proposed again by another. A close
reason seen only by the routine that opened the PR left the others free to
undo it.

- Before picking a change, a routine reads the ledger and the reasons on every
  closed-unmerged routine PR here, not only its own, and proposes nothing
  either one rules out.
- A reason not yet in the ledger becomes that run's one PR: the entry, `review: optional`,
  `cleanup`.
- A call the owner makes in a session goes into the ledger in the same PR as
  the change it decides.
- This repo is public: an entry says what was decided and why in terms a
  stranger may read, and links the PR (`#123`) instead of quoting a private one.
