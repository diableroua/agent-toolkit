# evidence-tests

Tests that prove something. Each test is tied to a rule that your project states, gives the same result every time, takes its expected value from the rule and not from the code, and is shown to fail when that rule is broken. For any project and language whose tests run from a command line.

```text
/evidence-tests:prove                      tests for the uncommitted changes, or for the current branch
/evidence-tests:prove A..B                 for a commit range
/evidence-tests:prove the tasks marked in docs/plan.md      or tasks and rules that you name
/evidence-tests:prove audit src/pricing    judges the tests that are there and changes nothing
/evidence-tests:prove audit src/pricing --fix
```

An agent with a clean context does the work, so it goes by the rules and not by what the author of the code meant. It lists the rules first, finds the tests for each, breaks the code on purpose and gives a verdict:

| Verdict | Meaning |
| :- | :- |
| proven | an independent expected value, deterministic, and seen to fail when the rule was broken |
| weak | survives a wrong version of the code, repeats the code, or checks only that something exists |
| flaky risk | depends on the clock, order, a race, a fixed port or leftovers |
| missing | no test |

When a right test fails on the real code, it has found a bug: you get the input and the wrong result, and the code is not touched. It is not for raising coverage.

It costs time and money, so it is not for every change. It is worth it where a mistake does harm (stored data, money, security, calculations that others rely on), and for tests that nobody has seen fail.

## The result

What was asked for gets numbers (P1, P2), and the agent adds the rules that it finds below them. `scripts/mutate.pl` keeps each verdict, and `scripts/proof.pl` judges by these, not by what the agent says:

- A rule is **proven** when a wrong version of the code made a test fail with the expected words, no other wrong version for this rule went unnoticed, and the file that was broken is still the same. When the same wrong version is tried again with the same command, the last verdict counts.
- A proof has **passed** when at least one rule is proven and every other one is left open by name, with a reason. You decide what is left open. Otherwise it has **failed**.

Nothing is recorded that the tests have not seen:

- A proof belongs to the folder and the branch in which it began. Runs in another worktree or on another branch are refused, and so is a result while the folder is on another one. Without a branch, and for an audit or a range, it belongs to the commit: record it before you commit the tests, or begin a new one.
- A range has to end at the commit that is checked out.
- It passes only when no file has changed since the last run in which a wrong version was noticed. Tests can be committed after that run, but after any other commit or edit a wrong version has to be tried again.
- An edit or a run that comes while the result is judged stops it.

Each result is a line in `evidence-tests/results.tsv` in the git directory, which all worktrees share and which is not part of the history. To know the files, git stores their contents as loose objects at each run and result, and removes them in time. Other tools can read the results. The fields are separated by tabs:

| Field | |
| :- | :- |
| time | seconds since 1970 |
| status | `passed` or `failed` |
| base, head | commits: the proof covers what lies between them |
| tree | the files as they were, uncommitted ones included. A later commit with exactly these files is covered too. Empty for an audit beside uncommitted changes, which it does not cover |
| branch | |
| words | how many rules are proven, and the open ones with their reasons |

The last line for the same head and tree counts. The result of an audit has the same commit as base and head, because it covers no change. What the result does not say: that the list of rules is complete, that all other tests are green, or that a test was not weakened between two runs. The list is shown to you for that reason.

## How it learns about your project

There is no configuration file. The agent looks in CLAUDE.md, AGENTS.md, guides, the README, package scripts, CI and the present tests for: where the rules are stated, how to run all tests, one file and one test, what must never be touched, and where a map of rules and tests is kept. It says what it had to assume. If something was hard to find, it proposes a short section for CLAUDE.md, which is added only when you agree. It does not guess about databases, ports or production: it uses temporary ones, or asks.

## How the code is broken safely

`scripts/mutate.pl` replaces one piece of text, runs the tests with a time limit, and puts the file back. It works in your folder, because a copy would need installed dependencies and build caches of its own.

- Before the first change it keeps the original outside the project, in the plugin's data folder. It writes into the file only after it has read there exactly what it expects, and it calls the file restored only after it has read it again. Git is never used for this, so uncommitted work is safe.
- If a run is stopped, the file is put back:
  - by the run itself, after a signal, when its caller has ended, or when it is asked to stop;
  - otherwise by a hook when an agent, a turn or the session ends, when you interrupt with Esc, and when the next session starts; by the next run in the project; and by `/evidence-tests:prove` after its agent. This also covers an agent of your own.
  - By hand: `perl scripts/mutate.pl --data FOLDER --recover --stop all`, where `FOLDER` is the one in `~/.claude/plugins/data/` whose name begins with `evidence-tests`.
- It puts a file back only if it holds exactly the mutant, or what an own write that failed has left there. Anything else may be your edit, so it stays as it is, with the mutant in it. You are then told where the original and the mutant are, how to compare them, and what to delete when the file is right. Until then no run of this plugin starts in that project.
- Tests that are red already stop it, and so does output that says that no test ran (`--tests-ran` overrules that). A mutant that does not build, a timeout, and a failure without the expected words do not count as killed. With `--build` it builds once more at the end, so that no mutant stays in what was built.
- One run at a time in a folder. Two proofs at the same time need two git worktrees: each has its own number, and stopping or ending one leaves the other alone. Their tests must not share a port, a database or another place outside the worktree. Esc and the end of the session stop both.

What it does not protect from:

- change-review has a copy of the script with a data folder of its own. The two do not see each other's runs, so do not start a proof and a task review in one folder at the same time.
- While a mutant is being tested, the file in your folder is wrong for some seconds. A development server or watcher picks it up, and so would a commit made in that moment. Do not edit the file meanwhile. An edit is kept, but you have to take the mutant out yourself. It is lost only if it is saved in the instant between the last look at the file and the write: usually under a tenth of a millisecond, on a busy computer up to some milliseconds.
- A computer that stops in the middle of a write can leave a mix of both versions. That is told and not repaired.
- If Claude Code is killed outright on Windows, a run can go on until it has tried its mutants. It puts the file back after each one. The start of the next session in this project tells you if it is still at work.
- At the time limit it ends the tests with the programs they started. On Windows a program whose own parent has already ended can go on, and on any system one that has made itself independent, like a build daemon.
- The time of the file changes. The tests run with your rights, as when you run them yourself.

Claude Code asks before each of these commands, because the script runs whatever command it is given. If you allow `Bash(perl *mutate.pl*)`, you allow any command inside it.

## In an agent of your own

The method is one skill, `evidence-tests:method`. An agent of your project can load it and add what only your project knows:

```yaml
---
name: test-engineer
description: ...
skills:
  - evidence-tests:method
---
```

Tried with Claude Code 2.1.357: the skill is loaded when the agent runs as a subagent, not when it is the main session (`claude --agent`). Without the plugin the agent still starts, and nobody is told that the method is missing. So let the agent file say what to do then.

## Cost

Measured with Sonnet, the first five with version 0.1:

| Task | Cost | Time |
| :- | :- | :- |
| Tests for one new function with four rules | $0.20 | 1.5 minutes |
| Audit of a small Python project, 8 rules and 8 tests | $0.31 | 3 minutes |
| Audit of a small Python project whose tests take two minutes, 6 rules | $0.28 | 10 minutes |
| Audit of one folder in a large TypeScript workspace, twice | $0.78 and $0.63 | 27 and 18 minutes |
| Two marked tasks of a plan in a small Python project, twice | $0.33 and $0.26 | 2.5 minutes each |

In the last one nearly all the time went into slow tests of other packages that ran for each surviving mutant. The method has since been told to spend at most five minutes on that. In the trial with slow tests, made afterwards, it took six.

## Requirements

Perl 5.14 or later, as for [change-review](../change-review/README.md#requirements), and on Windows Git Bash.

`perl tests/run.pl` uses invented projects in a temporary folder and takes about two minutes, on Windows three to five. It needs git.
