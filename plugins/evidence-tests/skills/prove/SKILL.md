---
name: prove
description: Has tests written that prove the stated rules a change touches, or audits existing tests - which rules are proven, weakly tested, flaky or not tested - by breaking the code on purpose and watching the tests. Use it when a feature or fix is finished and its behaviour matters, when the user asks for tests or doubts the ones there are, or when a bug got past the tests. Not for raising a coverage number, for making a red test green, or for throwaway code.
argument-hint: "[uncommitted | A..B | path] or audit [path] [--fix]"
---

# Prove

Arguments: $ARGUMENTS

An agent with a clean context does the work: it goes by the rules of the project, not by what the author of the code meant.

## 1. Start

Without `audit`, tests are to be written for a change: the given one, else the uncommitted changes, else the current branch since it left the default branch. With `audit`, the present tests of the path are judged, and only `--fix` or a clear wish of the user lets the agent change them. If `audit` has no path and the project is big, propose the area where a mistake does the most harm.

Start one `evidence-tests:test-engineer`. Its prompt holds only:

- the task: tests for which change, or an audit of which path, with or without fixing;
- rules that the user has stated in this conversation, in the user's words, marked as such;
- what the user has said must not be touched, and ports, databases or programs that are in use now;
- "Report in" and the user's language.

Do not add how you think the code works, which tests you find good, or what result you expect.

Do not edit the files concerned while it works: it changes them for moments, and puts them back.

## 2. Show

Give the user its report, the bugs first, without making it kinder. Then, as far as they apply, ask in one go:

- which bugs and weak tests to fix;
- its questions about rules that are nowhere stated. An answer belongs into the project's documents;
- whether to add the section that it proposes to CLAUDE.md. Show the exact text, and add it only after a yes.

Do nothing of this unasked. If the agent reports that a file could not be restored, begin with that.
