# Writing

**A human reads slowly, and every word costs them — past some length, it simply goes unread.** Producing text is free; the cost lands entirely on the reader.

**The opening carries the whole shape** — cause and trigger first, mechanism after and on request. It is the only part guaranteed to be read.

⚠️ **Use plain words and short sentences, in any language.** For technical things, use the established term — Japanese if one is in common use, otherwise the English word as is — never a coined one: 実時間 or wall time, not 壁時計.

★**Call a thing by what it does, in the reader's words — never by a name you gave it.** A tag, nickname, role, code or number coined during the work means nothing to someone who did not watch it being made, and each one comes back as "what is that?". Write what it does or what they will see: "the tasks saved in Todoist to look at later", not the tag's name. When a name must appear — a button they press, a page they open — say what it does in the same sentence. A pointer back ("the two heavy ones") carries its content: the reader returns cold.

★**In a reply, write an issue or PR as a link — `[#345](https://github.com/OWNER/REPO/issues/345)`, never a bare `#345`.** In the terminal a bare number has to be looked up; a link is one click. GitHub links `#345` by itself, so commits and PR bodies keep the short form.

★**When the choices can be listed, ask with a choice card, not in free text** — `AskUserQuestion` in the CLI, `request_decision` (`ask_decision` in its chat) in a claude.ai Project, whichever the tool list has. A click costs the reader less than typing an answer. This covers every listable question, not only one that changes the goal. ⚠️ Prose is the fallback only when no such tool is listed.

★**In a reply that needs the person's hands, hand over what it takes to finish in one pass** — a direct link to the exact page or setting, numbered steps, and values or commands to paste as is. Every lookup and click is theirs to pay. ⚠️ Never a secret: name where it is read from (`security.md`). Batch the approvals: first finish the reversible work that needs no one, then ask the rest at once. A question that changes what gets done is asked before the work.
