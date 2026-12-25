#!/bin/bash

# Put the exact wording of a change to the shared AI rules in front of the owner,
# as its own question in the PR body. The owner ticks boxes from the title and
# body, so a rule change under the general "Owner read the diff" box goes unseen.
#
# Usage: rule_change_ask.sh section [BASE]        print the part to paste into the PR body
#        rule_change_ask.sh check BODY_FILE < pr.diff
# `section` prints nothing when the commits since BASE (origin/main) change no rule.
# `check` exits 1, and prints the part to paste, when the body lacks it or quotes older wording.

set -euo pipefail

BOX='- [ ] Owner agrees to these rule changes'

# The part of the PR body that asks about the rule changes in the unified diff on stdin.
ask_from_diff() {
    awk -v box="$BOX" '
        function close_file() { if (open) print "```"; open = 0 }
        function readers(dir) {
            if (dir == "rules-cloud") return "every Claude and Codex session in a cloud container, in every repo"
            if (dir == "rules-workstation") return "every Claude and Codex session on a workstation, in every repo"
            return "every Claude and Codex session, on every machine and in every repo"
        }
        /^diff --git / {
            close_file(); in_hunk = 0
            # Either side counts: moving a file out of the rules removes a rule. git quotes a non-ASCII path.
            is_rule = match($0, /[ "][ab]\/claudecode\/rules(-cloud|-workstation)?\/[^ "]+/)
            if (!is_rule) next
            path = substr($0, RSTART + 3, RLENGTH - 3)
            split(path, part, "/")
            if (!asked) print "## This changes the standing rules AI sessions follow"
            asked = 1
            print "\n`" path "`, read by " readers(part[2]) ":\n\n```diff"
            open = 1
            next
        }
        !is_rule { next }
        /^@@ / { if (in_hunk) print "..."; in_hunk = 1; next }
        !in_hunk { if (/^(rename|new file|deleted file|old mode|new mode|Binary)/) print; next }
        # An unticked box in unchanged text would read as one more box to tick.
        /^ / { gsub(/\[ \]/, "[_]") }
        { sub(/[ \t\r]+$/, ""); print }
        END { close_file(); if (asked) print "\n" box }
    '
}

# GitHub saves a body edited on the web with CRLF, and a ticked box is still the same question.
normalized_body() {
    sed -E -e 's/[[:space:]]+$//' -e "s/^- \[[xX]\] (${BOX#- \[ \] })\$/- [ ] \1/" "$1"
}

case ${1:-} in
    section)
        # Pinned to what GitHub serves, whatever the local git config prefers.
        git -c core.quotePath=true -c diff.interHunkContext=0 -c diff.indentHeuristic=true \
            diff --no-ext-diff --no-textconv --no-color --diff-algorithm=myers -U3 -M \
            --src-prefix=a/ --dst-prefix=b/ "${2:-origin/main}...HEAD" | ask_from_diff
        ;;
    check)
        body_file=${2:?usage: rule_change_ask.sh check BODY_FILE < pr.diff}
        ask=$(ask_from_diff)
        [ -n "$ask" ] || exit 0
        body=$(normalized_body "$body_file")
        case $'\n'"$body"$'\n' in
            *$'\n'"$ask"$'\n'*) exit 0 ;;
        esac
        echo "This PR changes the shared AI rules. Paste this into its body, unticked, right after the first line:"
        echo
        printf '%s\n' "$ask"
        exit 1
        ;;
    *)
        echo "usage: ${0##*/} section [BASE] | check BODY_FILE < pr.diff" >&2
        exit 2
        ;;
esac
