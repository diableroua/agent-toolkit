# stage-link

Joins [Superpowers](https://github.com/obra/superpowers) and the plugins of this marketplace into one process of development. Superpowers brings the design, the plan and the build with tests first. The others bring what it lacks: a review that the author cannot steer, tests that are shown to fail, a comparison with what you wanted, a look back at the cost. This plugin says at the right moment which stage comes next, and shows before a merge what is missing.

It is thin on purpose: hooks, one list and a small record. It holds no text of Superpowers and changes none of its files, and none of the other plugins knows about it. Each of them works alone.

```text
claude plugin marketplace add diableroua/agent-toolkit
claude plugin install stage-link@diableroua-agent-toolkit
```

Superpowers stands in this marketplace as an entry that points to its own repository, fixed to the commit that was tested (7.1.0). The question below installs it for the project where you choose it, and nothing is written into your user settings. If you have it from another marketplace, that one is used.

## By the process or without it

In a git repository that has no answer yet, Claude asks before the first request that builds something. It does not ask for a question about the code or a fix of a line or two, and not in runs where nobody can answer (`claude -p`, the Agent SDK, CI). The answer is the ordinary setting of Superpowers in the project:

| `enabledPlugins` of the project | Meaning |
| :- | :- |
| `"superpowers@...": true` | by the process, from the next session on |
| `"superpowers@...": false` | without it: this plugin says and does nothing |
| no key | not asked yet, also when you have Superpowers on everywhere |

- A repository that only you have worked on keeps the answer in `.claude/settings.json`, any other in `.claude/settings.local.json`, for you alone. To change your mind, tell Claude or use `/plugin`.
- Claude Code reads project settings only from the folder where it starts. In a subfolder, or in a worktree without the file, Superpowers is not loaded. The plugin sees this and says so. Its question before a merge goes by the repository that is merged, wherever the session started.
- When the first design begins, Claude also asks, once, whether to add plugins of the process that are missing or off, and whether to switch off plugins that bring a second process for the same work (sdd, tdd, sadd, review and reflexion of context-engineering-kit). It changes this only after your yes. The stage of a plugin that is not there is named as not available and nobody demands it. It is asked once: `stage.pl status` names what got no answer.

## The stages

One list, `scripts/StageLink/Stages.pm`, holds the process. The texts of the hooks, the question before a merge, this table and the tests come from it, so a stage or a tool is replaced by changing one entry.

| Stage | Skill | Needed for | What shows that it was done |
| :- | :- | :- | :- |
| design | `superpowers:brainstorming` | every change that is not small | a new design or spec on the branch, or one that the plan names |
| plan | `superpowers:writing-plans` | every change that is not small | a new plan with tasks on the branch |
| build | `superpowers:subagent-driven-development` or `superpowers:executing-plans` | every change that is not small | commits on the branch, and no task left in the ledger while it exists |
| proof | `evidence-tests:prove` | tasks that touch stored data, money, calculations others rely on, security, access rights, migrations or concurrency | a passed last result on the branch; while evidence-tests keeps none, only that it was started |
| review | `change-review:review` | every change | a passed review of every commit of the branch |
| merge | `superpowers:finishing-a-development-branch` | every change | the branch is part of the default branch |
| settle | `spec-sync:compare` or `spec-sync:document` | the end of a stage or a release | its journal of decisions |
| retro | `agent-retro:retro` | about every ten merges; it suggests itself | its kept report |

- **A small change** (up to 60 changed lines in up to 3 files, tests and lock files not counted) that was shown whole and approved needs only the review and the merge. A fix of a line or two is just made.
- **Any other stage is left out only by you.** Claude gives its reason, and the question comes from a hook, so nothing is dropped behind your back. The question names a size: when the branch grows past it, the yes does not hold any more. It holds for its branch only; given on the default branch, for the first branch made from that commit. The reason is kept and shown once more in the question before the merge.
- **You are asked** about the design, the plan and the merge. In between the stages follow each other. On a task branch of this process blockers and majors of the review are fixed without asking, in the work of others they are only reported; the rest is listed beside the merge question. Commits on a task branch need no question, a commit on the default branch does. Merging, pushing and publishing stay separate decisions.
- **Each task is reviewed inside the build** where the skill has it reviewed: by the agent `change-review:task-reviewer`, unless the project names a reviewer of its own. Without that agent, as with an older change-review, the reviewer of Superpowers stays. It is no stage and leaves no record, so the question before a merge says nothing about it.
- **Parts that do not depend on each other** (no common files, state or order) can become separate plans, each in its own worktree and branch, built at the same time by agents, reviewed separately and merged one by one with all tests after each merge. Claude offers this with the plan and says when it is not worth it. Superpowers splits work into plans too, but builds one after the other.

## What is guaranteed and what is text

Hooks guarantee that a text arrives and that a question is asked. Whether Claude does what the text says is up to the model.

| By a hook | Only text |
| :- | :- |
| the rule at the start of a session and after a compaction, and where the branch stands | that a design begins at all, and is approved before code |
| at the start of a stage: what holds here and which stage is next | that the next stage begins by itself |
| one reminder at the end of a turn when the next stage was neither begun nor offered | that Claude follows it |
| before a merge or push into the default branch: a question that names the stages that are missing, failed, unfinished or were left out | no commit on the default branch |
| your yes before a stage is recorded as left out | that Claude raises a doubt instead of dropping a stage; the merge question shows what was dropped |
| the final reviewer of Superpowers is refused where change-review does this | the lines in the plan that mark risky tasks |
| the ledger of Superpowers, with the decisions made during the build, is copied before it is deleted | that change-review reviews each task of the build |

- The hooks see what Claude runs: not your own terminal, not scripts or aliases that merge. The question is a reminder, not a protection. Claude could also write a consent straight into the record, past the question.
- `git merge`, `git pull` of another branch, `git push` and `gh pr merge` are read from the command line. If something goes into the default branch and what it is cannot be read (a variable, a commit that is not here), it asks. A rebase, reset, cherry-pick or `branch -f` on the default branch is not asked about at once, but at the push.
- A merge counts as settled when it really happened after its question. A no, or a merge you made in your own terminal, leads to the question at the push.
- change-review asks about an unreviewed merge too. Claude Code shows one prompt with the words of whichever hook was faster, so the missing stages are also shown beside it.
- Where nobody can answer, as in `claude -p`, Claude Code turns the question into a refusal. A `claude -p` that is started inside another session inherits its entry point, so it can still get the question at the start: start it with `STAGE_LINK=off`, which switches the plugin off.
- "Done" means: there is a new file, a commit or a passed result. For the design and evidence-tests it can mean only that the stage was started and work went on; a failed result always counts for more.

Known limits, for a later version:

- A program of the Agent SDK with a person before it gets no question at the start either.
- A commit made on the default branch goes out unasked with a branch that was cut from it and merged after its question.
- `gh api`, `git fetch . branch:main` and `git update-ref` are not read as merges.
- `git push origin "$BRANCH"` is taken for the current branch, also when the variable names the default one.
- A merge inside `bash -c`, or with git called by its full path, is asked about once more at the push.
- A stage begun on a branch that is renamed later is forgotten.

## Where it keeps things

In the git directory that all worktrees share, never in the history: `stage-link/stages.tsv`, one line per event with its branch, and `stage-link/ledgers/`, for all worktrees. Deleting the folder loses only what is not in files: which stages were left out and why, and what you declined.

To see where a branch stands: `perl scripts/stage.pl status` in its folder.

## Cost

Measured with Sonnet, in small invented projects:

- **Text:** about 1,400 tokens for a change that goes through all stages, estimated from the length of the texts: 250 at the start of a session, 80 to 450 at the start of a stage. In a project without the process: none.
- **Work:** the stages cost far more than this plugin. A feature with design, plan, build, proof and review cost about $1, a small change with its review about $0.30, a typo $0.05. A larger model and a larger project cost more.
- **Time of the hooks**, on a Windows computer where starting Perl alone takes 0.04 s: 0.05 s for every shell command, 0.25 to 0.35 s for one that deletes, 0.3 to 0.5 s for a push of a branch, about 1.2 s before a merge and 0.3 s after it, 0.4 s at the start of a session, 0.6 s at the start of a stage, 0.1 s at the end of a turn and about 1 s on a branch with open stages. On a computer under full load two to three times as much.

## Requirements

Perl 5.14 or later and git, as for [change-review](../change-review/README.md#requirements).

`perl tests/run.pl` uses invented projects and takes a few seconds on Linux and three to five minutes on Windows. A test compares this file with the list, one compares the copied parser with that of change-review, and another looks whether Superpowers still has the names that the list uses, if `SUPERPOWERS_DIR` names a copy of it. Run it before the pin is moved.
