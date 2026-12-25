# Pull requests

★**Write only what the diff cannot say.** A reader should finish the body able
to ask "which lines?" and never "why?". Do not restate the changes: a filename
or a function in the body goes stale the moment the branch moves, and the diff
already shows it. The why stays even when a comment in the diff says it,
because reviewers read the body first. A human stops reading early, so add a
sub-bullet only when the reader needs it, and hide nothing behind `<details>`.
All of this holds for a commit body too.

★**As short as the reader needs, and no shorter.** Open with what changes
for the user in one sentence. Cut what the reader does not need: acceptance
criteria, red-first steps, what was tried, which the commits hold. Keep the
explanation a change needs to be understood, however long it is. When a push
changes the PR, update the body without letting it grow.

**A title carries the purpose and nothing else** — `type(scope): purpose`, about
50 characters, no script names, no jargon, no counts: a number means nothing
until the body says what it is scale of.

★**Name what checked the change** — a job, a hook, a command run by hand, in
one list. A name can be looked up; prose saying checks passed cannot. If
nothing checked it, say so plainly: that is the finding, and "none" hides it.

**Add a checklist box only for what no machine can check.** Every box ends up
ticked, so an empty one at merge cannot be told from an ignored one.

⚠️ **On a public repo, write nothing a stranger shouldn't read** — no repo they
cannot open, no server layout, nothing on where secrets live, nothing on the
owner's employer, home, health, family or hours. Check the visibility first: an
edit does not unpublish. A second model reviews each public write
(`bin/claude_public_privacy_check.sh`); it is a backstop, not the care itself.

**One PR per change, ideally one commit.** Fill the repo's PR template, if it
has one.

★**Answer AI review findings for two rounds at most** — a round is one batch
of them answered, by a push or by replies. After the second, push nothing for
them and reply to none, since each reply buys another review: add what is left,
from later pushes too, to the repo's open issue `AI review findings left over`
(open it if absent), one comment per PR with a link per finding. One exception:
a wrong `must-fix` still holding the gate gets one reply saying why; if it still holds the gate after that, leave the PR unmerged and hand it to the owner. ⚠️ A
finding that does break something is not a leftover: leave the PR unmerged,
tell the owner, and rethink the change.
