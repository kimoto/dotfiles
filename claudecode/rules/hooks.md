# Hooks

**CI decides; a hook runs the same checks earlier, so never assume one ran.**
An installer in the repo is not an installed hook — look in `.git/hooks/`. On a
CI failure, read `gh run view <id> --log-failed` before guessing.

**A hook calls the scripts CI calls, never a quick copy of a check**: the two
drift apart and both still say OK.

★**Under a second before a commit, under ten before a push** (`latency.md`),
or people type `--no-verify`. The secret scan belongs before the commit anyway:
CI sees it only after it is in history. Time by CPU seconds, not the wall
clock, which moves with whatever else the machine is doing.
