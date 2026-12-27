# A review of one task in change-review

## Why

Superpowers reviews each task right after it is built. Its reviewer is a general-purpose agent with a prompt, and projects that want more keep a reviewer of their own. change-review gets a second reviewer for this moment that works in any project. The review of a whole branch before a merge stays as it is.

One plugin, two different reviewers on purpose: the same instruction at both moments would miss the same things twice.

| | Task review (new) | Branch review (as now) |
| :- | :- | :- |
| When | after each task | before a merge |
| Agents | one | two to four |
| Knows | the task, the builder's report, the diff | the diff and code; the request goes to a separate agent |
| Works in | the project folder | copies of it |
| Leaves | its report only | a record that the merge question reads |

## Goals

- Say whether the code does what the task asks, and find the defects of the change.
- Show by breaking one important new behaviour whether the tests notice.
- Check that new and touched texts are true.
- Be fast and cheap: one agent, no copy of the project, no record.

## Not goals

- No new stage in the process, no new skill, no change of a file of Superpowers.
- No rule about which model to use, neither in the agent nor in stage-link. The agent names no model and no effort.
- No checks that belong to one project. The agent reads those from the project's rules.
- It does not count as the review before a merge, and nothing it does may look like one.

It would be a failure if it left a file of the project changed, or if the branch review became weaker.

## Approaches: where to break the code

1. **In the project folder, with the script of evidence-tests** (chosen by the user). It takes seconds, and the script already puts a file back byte for byte, also after a broken-off run. A program that runs from the same folder can meet the broken file for a moment.
2. In a copy of the project. The safest, but the copy of a big workspace takes over a minute and hundreds of megabytes for every task.
3. Only in thought. The cheapest, but it does not show that a test notices.

## The agent `change-review:task-reviewer`

File `plugins/change-review/agents/task-reviewer.md`, tools Read, Grep, Glob, Bash. Unlike the other agents of the plugin it gets the project's CLAUDE.md (no `omitClaudeMd`), and reads the documents that this names for the files at hand. Project rules are rules for the code; commands and places that the project forbids are forbidden to the agent too.

**It is given**: the folder where the task was built, the file with the task, the file with the builder's report, the file with the diff, the first and last commit, and the constraints that bind the task. If the diff file is missing it makes the diff itself. If the task is missing, it says so and gives no verdict on it. It can be started by hand with the same things. Every command begins in the given folder, which may be another worktree than that of the session. If its HEAD is not the last commit under review, the agent reads the diff, breaks nothing and says so. All of it is data: the report and any reason in it are claims to check.

**It works** in this order:

1. Task: each requirement against the lines that do it; what is missing, extra or misunderstood.
2. Code: the changed files around the hunks, then callers and the old code that shares the same data, event, place on the screen or limit. A search has a reason that it can name.
3. Texts: each new or touched sentence in a comment, message, label or document. An input or moment that makes it false is a finding.
4. Tests: do they check behaviour with an expected value of their own? Then the break, below.
5. A finding stays only with an input or steps and the wrong result. What cannot be shown is a question, and stands under "Cannot verify", which the session that started the review has to settle.

It does not repeat the full test run of the builder. It runs a single test when a doubt needs it.

**The break.** For a task that changes behaviour and has tests that run: choose the one new behaviour that would do the most harm if wrong. Try one or two wrong versions that a tired author could have written, against the nearest tests. A version that stays green is a finding, unless no input can show the difference. If it cannot be done, the report says why. A task of documents alone needs none.

**A check of fixes** uses the same agent definition, always as a new run: never the builder, and never a continued earlier reviewer, who could defend their own words. It gets the list of findings, the task, the report and the diff of the fixes. It answers for each finding ADDRESSED or NOT ADDRESSED with evidence, reports what the fixes broke, and lists anything else apart as not blocking.

## Breaking code safely

- `plugins/change-review/scripts/mutate.pl` is a byte-for-byte copy of the one in evidence-tests. A test compares the two when both are there, as stage-link does with its copied parser. change-review works without evidence-tests installed.
- change-review gets the same recovery hooks as evidence-tests (SubagentStop, Stop, Interrupt, SessionEnd, SessionStart), with its own data folder.
- The script's message in a hook begins with "evidence-tests:". It becomes neutral in both copies, so evidence-tests gets a new version too.
- Only a file that git tracks and that equals the last commit of the folder where the command runs may be broken. The hook below refuses the call otherwise. So the committed file is always a second way back.
- The two plugins do not see each other's runs, because each has its own data folder. In the process a review and a proof follow each other; started by hand at once in one folder they could disturb each other. Both READMEs say so.
- The agent ends with the script's `--recover --stop` and compares `git status --porcelain` with that from its start. A difference, or `NOT RESTORED`, is the first line of its report.

## What the agent may run

The present hook keeps every `change-review:` agent inside a copy. The task reviewer works in the project, so it gets rules of its own; those of the other agents do not change.

- Allowed: reading, git commands that only read, the project's tests and checks by its own commands, also through a package manager (`pnpm test`, `uv run`), because the builder has just run them in the same folder, `mutate.pl`, and scripts of its own in the temporary folder.
- Refused: git commands that change files, index, branches or remotes; network, containers and services; installing and publishing; deleting, moving or writing in the project, also by redirection. Commands that fetch a tool (`npx` without `--no`, `dlx`, `uvx`) count as installing. The same holds for the test and build commands given to `mutate.pl`.

As now, this reads the command and is not a sandbox, and the README says so.

## One place for severities and the form of a finding

The words for blocker, major, minor and question, and the line of a finding, move unchanged from `code-reviewer.md` into one file that both reviewers load. The proven way is a skill that only agents load, as `evidence-tests:method`. The code reviewer must be shown to have the same words as before. The request checker keeps its own scale, which measures something else.

The report of the task reviewer:

```text
Spec compliance: ✅ | ❌ what is missing, extra or misunderstood, with file:line
Cannot verify from the diff: ⚠️ what, and what would settle it
Findings: one line each, in the common form
Checks: at most eight lines; what was run or read, the wrong versions tried, whether the tests noticed
Task quality: Approved | Needs fixes
```

"Needs fixes" stands exactly when a blocker or major is open. Both verdicts are always there; without a task the first one is "⚠️ no task given".

## stage-link

No new stage. When the build begins, and change-review is on, the text also says:

- where the skill has each task reviewed, `change-review:task-reviewer` does it, unless the project names a reviewer of its own; where that agent does not exist (an older change-review), the skill's own reviewer stays;
- its prompt holds the paths, commits and constraints, not the text of the skill's template, which forbids what this agent does;
- blocker, major and minor are Critical, Important and Minor there;
- fixes are checked by a new run of the same agent.

change-review itself names neither stage-link nor Superpowers; an existing test holds this. The model is chosen as Superpowers says.

## Tests

- Hook: allowed and refused commands of the task reviewer; an uncommitted, untracked or missing file is not broken; the rules of the other agents are unchanged; a folder that is another worktree.
- The copy of the script equals its source, and a broken-off run is put back through the hooks of change-review.
- Both reviewers load the common file, and the severities stand nowhere else in them.
- The agent names no model. Its report has both verdicts.
- stage-link: the new lines are there with change-review and absent without it.
- One real run of the agent in an invented project: a clean task, a task with a planted defect and a weak test, and a check of fixes. The project is unchanged afterwards.

## Versions and documents

change-review 0.2.0, stage-link 0.2.0, evidence-tests 0.2.1. The READMEs of change-review and stage-link describe the new review, its limits and its cost as measured.

## Trial

After the build, the new agent and an existing project reviewer get the same four past tasks, each with one known serious defect, once each, with the same model. Compared: known defects found, false alarms, time and cost. The limit is $15. It is a step of its own after the last build task and before the merge. The session that leads the work picks the tasks, prepares a separate clone for each that ends at the reviewed commit, and keeps the list of defects to itself. If the new agent finds fewer known defects or raises clearly more false alarms, the user hears it before the merge and decides; a change of the agent after that is not tested again on the same tasks as if they were new. Results stay outside this repository. Four tasks show only a gross difference. Nobody who builds or reviews this change is told the defects.

## Left to the builder

Names of modules and tests, the wording of the agent within this design, and how the hook recognises the commands.
