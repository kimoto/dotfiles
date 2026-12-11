# Backups

★**Anything moved off the machine: record the sha256, read it back, compare,
and delete the original only after it matches.** An upload that exited 0
proves nothing about what was stored.

★**What would hurt if it leaked is encrypted with `age -r` before it leaves.**
Trust no provider; the key never sits beside the backup, and a store's
credential never sits inside that store.
Making or changing a backup: the `backups` skill.
