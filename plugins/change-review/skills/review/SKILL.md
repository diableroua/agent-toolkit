---
name: review
description: Independent review of a finished change by agents that do not see the author's view - defects in the code, and what was asked but not done or done but not asked. Offer it when a piece of work is finished, and before merging or pushing to the default branch or merging a pull request. Also use it when the user asks to review a branch, uncommitted changes, a commit range or a pull request.
argument-hint: "[uncommitted | A..B | branch | #PR] [--comment]"
allowed-tools: Bash(perl "${CLAUDE_PLUGIN_ROOT}/scripts/collect.pl" *) Bash(perl "${CLAUDE_PLUGIN_ROOT}/scripts/record.pl" *)
---

# Review a change

Arguments: $ARGUMENTS

You probably wrote this change, so you are not its judge. Scripts and separate agents do the review; you carry their words to the user.

## 1. Gather

In the repository, with the Bash tool:

`perl "${CLAUDE_PLUGIN_ROOT}/scripts/collect.pl" --session ${CLAUDE_SESSION_ID} TARGET`

TARGET is `uncommitted`, a range `A..B`, a branch, or `#N` for a pull request. Leave it out for the current branch. If you have a scratchpad directory, add `--out` with its path. If the script fails, show its message and stop.

## 2. Two reviewers

Start `change-review:code-reviewer` and `change-review:request-checker` at the same time, each with exactly the prompt line the script printed. Add nothing: a hook refuses other prompts. For size `small` start the request-checker with model `sonnet`.

## 3. Refute

Merge findings with the same cause. If any is `blocker` or `major`, start one `change-review:verifier` with the code reviewer's `Material:` line, then `Findings:` and those findings, numbered and in the words of the reviewers. Do not add your opinion. Of the request-checker's findings pass on only `Missing or different`, as a statement of what the code does or lacks. `Not asked for` needs no verifier: the diff proves it.

Drop what is refuted. Show what is unproved as a question.

## 4. Show

In the user's language, one numbered list, the worst first: severity, file:line, what breaks and when, the fix. Include what is missing from the request and what nobody asked for. After the list:

- the number of refuted findings, if any;
- questions, unclear points of the request, and the script's notes;
- "read first", if the code reviewer gave it.

If no request was found, say that the change was not compared with one. If you disagree with a finding, keep it and add your reason marked as the author's view.

Record the result: `perl "${CLAUDE_PLUGIN_ROOT}/scripts/record.pl" passed MATERIAL`, with the code reviewer's folder. Use `failed` instead of `passed` while a `blocker` or `major` is open.

Then ask which numbers to fix, and change nothing before the answer. If the user has already said what to fix, in the arguments or before, do not ask again.

## 5. Fix

Fix the chosen numbers and nothing else. Then check the fixes alone:

`perl "${CLAUDE_PLUGIN_ROOT}/scripts/collect.pl" --fixes MATERIAL`

Start `change-review:verifier` with the `Material:` line it prints, then `Fixes for:` and the chosen findings. Tell the user what is fixed and what is not. Do not start another round without being asked.

Record the result with the new folder: `passed` when no `blocker` or `major` is open, or when the user has seen the open ones and chose to leave them. If the user chooses to fix nothing, record that choice with the first folder.

## Comments on a pull request

Only when the user asks for them or gave `--comment`, and only after the list: post the numbers the user chose as one review with `gh api repos/OWNER/REPO/pulls/N/reviews --input FILE`, with `event` `COMMENT`, `commit_id` the reviewed head, and one entry in `comments` (`path`, `line`, `side` `RIGHT`, `body`) per finding. GitHub accepts only lines that the diff shows: put other findings in `body`. Write in the language of the pull request.
