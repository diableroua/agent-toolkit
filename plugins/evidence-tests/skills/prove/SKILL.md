---
name: prove
description: Has tests written that prove stated rules, or audits existing tests - which rules are proven, weakly tested, flaky or not tested - by breaking the code on purpose and watching the tests. Use it for risky work (stored data, money, security and access, calculations that others rely on, concurrency), for tests that were written without being seen to fail first, for tasks that a plan marks for it, when a bug got past the tests, and when the user doubts the tests or wants them audited. Not after every change - where each test failed before the code was written and a mistake does little harm, it only costs. Not for raising a coverage number, for making a red test green, or for throwaway code.
argument-hint: "[uncommitted | A..B | path | tasks or rules, or a plan] or audit [path] [--fix]"
allowed-tools: Bash(perl "${CLAUDE_PLUGIN_ROOT}/scripts/mutate.pl" --data "${CLAUDE_PLUGIN_DATA}" --recover *) Bash(perl "${CLAUDE_PLUGIN_ROOT}/scripts/proof.pl" --data "${CLAUDE_PLUGIN_DATA}" *)
---

# Prove

Arguments: $ARGUMENTS

An agent with a clean context does the work: it goes by the rules of the project, not by what the author of the code meant. Scripts keep what it has shown.

## 1. Start

Without `audit`, tests are to be written: for the given change or path, for a list of tasks or rules, or for the tasks that a given plan marks for proof (if it marks none, ask which); else for the uncommitted changes, else for the current branch since it left the default branch. With `audit`, the present tests of the path are judged, and only `--fix` or a clear wish of the user lets the agent change them. If `audit` has no path and the project is big, propose the area where a mistake does the most harm.

In the folder of the change, with the Bash tool:

```
perl "${CLAUDE_PLUGIN_ROOT}/scripts/proof.pl" --data "${CLAUDE_PLUGIN_DATA}" begin TARGET <<'END_OF_ASKED'
Task 3: refunds, docs/plan.md
A refund is never larger than the payment.
END_OF_ASKED
```

TARGET is `uncommitted`, a range `A..B` that ends at the commit that is checked out, `branch` or `audit`; leave it out when none was named. Between the marks stands what was asked for by name, one task or rule in a line, in the words of the user or the plan and complete; nothing if nothing was named. It prints a `Proof:` number and the list. If it says that a result cannot be kept, go on without the number and without the commands that need it.

Start one `evidence-tests:test-engineer`. Its prompt holds only:

- the task: tests for which change or list, or an audit of which path, with or without fixing, and the folder;
- the line `Proof: ID` and the numbered list, as printed;
- where the tasks stand, and rules that the user has stated in this conversation, in the user's words, marked as such;
- what the user has said must not be touched, and ports, databases or programs that are in use now;
- "Report in" and the user's language.

Do not add how you think the code works, which tests you find good, or what result you expect.

Tell the user in one line: while it works, do not edit the files under test and leave no server or watcher running on them, because each of them holds a wrong version for moments.

Two proofs can run at the same time only in two worktrees, each with its own agent and number, and only if their tests share no port, database or other place outside the worktree. In one folder they run one after the other.

When the agent has ended, in whatever way, also when it was stopped, failed or its report is missing, run this before anything else (without a number leave `--proof ID` out):

`perl "${CLAUDE_PLUGIN_ROOT}/scripts/mutate.pl" --data "${CLAUDE_PLUGIN_DATA}" --recover --stop --proof ID`

It ends a run that is still at work and puts the file back. If it says `NOT RESTORED`, begin your answer with that, in full.

## 2. Record

`perl "${CLAUDE_PLUGIN_ROOT}/scripts/proof.pl" --data "${CLAUDE_PLUGIN_DATA}" result ID`

It judges every rule on the list by the runs that it has seen, not by the report, and keeps `passed` or `failed` with the present commit and files. Passed means: at least one rule is proven, and every other one is left open by name. Add `--open "NUMBER: reason"` for a rule only when the user has decided to leave it open, or when all that survived is a mutant that no allowed input can tell from the right code, and you have checked the reason yourself. A bug or a missing test is no such reason.

Run it at once, before you edit or commit anything. `Not recorded` means that there is no result, and why: a run is at work, the folder is on another branch or commit, or files have changed since the last run. If it asks for a mutant again, start the agent for that; for another commit or branch begin a new proof. Never undo a change of the user to get a result.

## 3. Show

Give the user the report, the bugs first, without making it kinder, and the recorded result with every open rule. Where report and result differ, say so. Then, as far as they apply and the user has not settled them before, ask in one go:

- which bugs and weak tests to fix, and which rules to leave open;
- the agent's questions about rules that are nowhere stated. An answer belongs into the project's documents;
- whether to add the section that it proposes to CLAUDE.md. Show the exact text, and add it only after a yes.

Do nothing of this unasked. After fixes start the agent again with the same number for the rules that are open: a change of a file makes void what was shown on it. Then record once more, also when only a decision to leave a rule open was new.
