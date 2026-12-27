# Task review Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** change-review gets an agent that reviews one task right after it is built, and stage-link says when to use it.

**Architecture:** One new agent works in the folder where the task was built. A hook limits its commands; the mutation script of evidence-tests, copied byte for byte, breaks code and puts it back. Severities move into a skill that both reviewers load. stage-link only gets text.

**Tech Stack:** Perl 5.14 with standard modules, git, Markdown agents and skills of Claude Code.

**Spec:** docs/superpowers/specs/2026-12-27-task-review-design.md

## Global Constraints

- The repository is public: no names of other projects, no personal paths, addresses or transcripts.
- Perl 5.14, standard modules only; Linux, macOS and Windows (Git Bash). Tabs, and the style of the files beside.
- Files of Superpowers are not changed. change-review and evidence-tests name neither stage-link nor Superpowers in scripts, skills and agents.
- No model and no effort in the agent or in the new texts.
- The branch review stays as it is: its agents, prompts, copies, record and merge question behave as before.
- Versions: change-review 0.2.0, stage-link 0.2.0, evidence-tests 0.2.1.
- Tests: `perl plugins/NAME/tests/run.pl`, on Windows with a timeout of ten minutes. While working, run the single file: `perl plugins/NAME/tests/FILE.t`.
- Commits on the branch `task-review`. No push.

## Review Focus

- The task was built in another worktree than the session's: the guard judges the folder of the command, not of the session (Task 2).
- `mutate.pl` in a folder whose path has blanks, or with `--file` as an absolute path: the same answer as for a relative one (Task 2).
- A here-document with mutants holds `>>>>>>>`, `rm` or `git push`: this is data, not a redirection or a command (Task 2).
- The agent is stopped in the middle of a break: the file is back when the agent has ended (Task 1).
- stage-link is new and change-review old: the text leaves Superpowers' reviewer in place (Task 4).

---

### Task 1: The mutation script in change-review

**Files:**
- Create: `plugins/change-review/scripts/mutate.pl` (copy of `plugins/evidence-tests/scripts/mutate.pl`), `plugins/change-review/tests/mutate.t`
- Modify: `plugins/evidence-tests/scripts/mutate.pl` (the prefix in `recover_all`), `plugins/evidence-tests/tests/stop.t`, `plugins/evidence-tests/.claude-plugin/plugin.json`, `plugins/evidence-tests/README.md`, `plugins/change-review/hooks/hooks.json`

**Interfaces:**
- Produces: `perl "${CLAUDE_PLUGIN_ROOT}/scripts/mutate.pl" --data "${CLAUDE_PLUGIN_DATA}" --file FILE [--seconds N] [--build COMMAND] -- COMMAND < MUTANTS`, and `... --recover --stop`.

- [ ] **Step 1: Write the failing tests**
  - `stop.t`: the `systemMessage` of `--recover --hook SessionStart` after a killed run begins with `Mutation run: ` and does not hold `evidence-tests:`.
  - `mutate.t`, "the same script": `is(read_file(own), read_file("../evidence-tests/scripts/mutate.pl"))`, skipped when evidence-tests is not beside it.
  - `mutate.t`, "the same hooks": every hook command with `mutate.pl` in the hooks.json of evidence-tests stands under the same event, with the same matcher, arguments and timeout, in that of change-review.
  - `mutate.t`, "a run whose agent has ended": in `repo()` start a run whose test hangs on the mutant, wait until the mutant is in the file, kill the run with KILL, run the SubagentStop command of hooks.json; the file is equal to the original.
- [ ] **Step 2: Run them**: `perl plugins/change-review/tests/mutate.t` and `perl plugins/evidence-tests/tests/stop.t`. Expected: both FAIL.
- [ ] **Step 3: Change the prefix to `Mutation run: `, then copy the script; add the five events of evidence-tests to the hooks.json of change-review beside its present hooks.** The description of the hooks names the new duty.
- [ ] **Step 4: README of evidence-tests**: under "What it does not protect from" one point: change-review has a copy of the script with a data folder of its own; the two do not see each other's runs, so do not start a proof and a task review in one folder at the same time. Version 0.2.1.
- [ ] **Step 5: Run all tests of both plugins.** Expected: every file `ok`.
- [ ] **Step 6: Commit** "Give change-review the script that breaks code and puts it back".

### Task 2: What the task reviewer may run

**Proof:** evidence-tests

**Files:**
- Create: `plugins/change-review/scripts/ChangeReview/TaskRules.pm`, `plugins/change-review/tests/task-rules.t`
- Modify: `plugins/change-review/scripts/guard-merge.pl` (dispatch at the top), `plugins/change-review/scripts/ChangeReview/Shell.pm` and `plugins/stage-link/scripts/StageLink/Shell.pm` (the same change)

**Interfaces:**
- Consumes: `run_through($text, $powershell, $scope, $handler)`, `program(@words)`, `nested($program, @args)` from `ChangeReview::Shell`; `git`, `lines`, `slashes`, `native` from `ChangeReview::Git`.
- Produces: `ChangeReview::TaskRules::answer($input)`: the JSON of a refusal, or `''`; the same form as `ChangeReview::Cage::answer`. `guard-merge.pl` calls it when the decoded `agent_type` is exactly `change-review:task-reviewer`; every other `change-review:` agent still goes to `Cage`.
- `Shell.pm`: when `$scope->{redirect}` is a code reference, it is called with `($target, $scope)` for each output redirection to a file (`>`, `>>`, `2>`, `&>`, `>|`), also in nested commands. Without it nothing changes.

Rules. The folder is `cwd` of the call, changed by `cd` and `git -C` in the command; "the project" is the git working tree of that folder. Temporary places are those outside the project and outside the home folder's `.claude`, and `/dev/null`.

| Runs | Is refused |
| :- | :- |
| `git status`, `diff`, `log`, `show`, `blame`, `grep`, `ls-files`, `ls-tree`, `cat-file`, `rev-parse`, `rev-list`, `merge-base`, `describe`; `git branch --show-current` | every other git command, and `--output` with an allowed one |
| tests and checks: `npm test`, `npm run x`, `pnpm test`, `pnpm exec x`, `pnpm --filter a test`, `yarn test`, `poetry run x`, `uv run x`, `npx --no x`, `node_modules/.bin/x`, `python -m pytest`, `cargo test`, `go test ./...` | installing, adding, removing, publishing; `npx x` without `--no`, `npm exec x` without `--no`, `dlx`, `uvx`, `bunx`, `pnpx` |
| reading; writing outside the project | `rm`, `mv`, `cp`, `tee`, `sed -i`, `perl -pi`, `touch`, `Set-Content` and their like, and redirections, with a target in the project |
| `mutate.pl` of this plugin with a committed file, and `--recover --stop` | `mutate.pl` with a file that is missing, untracked or differs from HEAD, staged or not; a second `mutate.pl` that is not in this plugin's folder |
| | network, containers, services, `gh`, `claude`, `kill` and the other programs that `Cage` forbids; deleting is refused only in the project |

The command after `--` and that of `--build` in a call of `mutate.pl` are judged by the same rules, whether given as words or as one quoted argument. A target that only the shell knows (`$OUT`) is refused, except `$TMPDIR/...`.

- [ ] **Step 1: Write the failing tests** in `task-rules.t`, with the helper `decision($command, cwd => $dir)` modelled on `cage.t`, in a `repo()` with one committed file `price.js`, one changed file, one untracked file and one linked worktree:
  - each command of the left column `is 'runs'`, each of the right column `is 'deny'`;
  - `git -C WORKTREE status` runs; `cd WORKTREE && perl MUTATE --file price.js ...` runs while `price.js` is changed in the main folder, and is refused the other way round;
  - `--file` relative, absolute, and in a folder with a blank give the same answer;
  - mutants in a here-document with the lines `>>>>>>> FAIL: x`, `rm -rf src` and `git push` run;
  - `-- pnpm test` runs; `-- 'cd web && npm ci'` and `--build 'npm install'` are refused;
  - `node --test > price.js` is refused, `node --test 2>&1 | tail -5` and `node --test > /dev/null` run;
  - `git push` by the task reviewer is refused and not asked about;
  - `node --test` by `change-review:code-reviewer` in the project is still refused by the old rule.
- [ ] **Step 2: Run** `perl plugins/change-review/tests/task-rules.t`. Expected: FAIL, the module is missing.
- [ ] **Step 3: Implement** the callback in both `Shell.pm`, then `TaskRules.pm` and the dispatch. Share the list of forbidden programs with `Cage` by exporting it, not by a copy. Each refusal says in one sentence what to do instead.
- [ ] **Step 4: Run** `task-rules.t`, `cage.t`, `guard-merge.t` and `plugins/stage-link/tests/commands.t`. Expected: all pass, the last three unchanged.
- [ ] **Step 5: Commit** "Limit what a reviewer in the project folder may run".

### Task 3: The agent and the common severities

**Files:**
- Create: `plugins/change-review/agents/task-reviewer.md`, `plugins/change-review/skills/findings/SKILL.md`, `plugins/change-review/tests/agents.t`
- Modify: `plugins/change-review/agents/code-reviewer.md` (the section "Report"), `plugins/change-review/README.md`, `plugins/change-review/.claude-plugin/plugin.json`, `.claude-plugin/marketplace.json` and `README.md` (one line each: the plugin also reviews single tasks)

**Interfaces:**
- Consumes: the commands of Task 1, the rules of Task 2.
- Produces: the agent type `change-review:task-reviewer`; its input lines `Folder:`, `Task:`, `Report:`, `Diff:`, `Commits: BASE..HEAD`, `Constraints:`, and for a check of fixes also `Findings:`.

- [ ] **Step 1: Write the failing tests** in `agents.t`:
  - `skills/findings/SKILL.md` has `user-invocable: false` and holds the entry line ``severity | file:line | what breaks | when: ... | ran or read``, the meaning of `ran`, and the four severities, word for word as in `code-reviewer.md` at commit `a4b9195` (put these words into the test);
  - `code-reviewer.md` and `task-reviewer.md` have `change-review:findings` under `skills:`, and neither holds a line that begins with `- **blocker**`;
  - `task-reviewer.md` has the tools `Read, Grep, Glob, Bash`, no `model`, `effort` or `omitClaudeMd`;
  - it holds `Spec compliance:`, `Cannot verify from the diff:`, `Task quality: Approved | Needs fixes`, `ADDRESSED`, `NOT ADDRESSED`, `--recover --stop` and `git status --porcelain`;
  - the version is 0.2.0.
- [ ] **Step 2: Run** `perl plugins/change-review/tests/agents.t`. Expected: FAIL.
- [ ] **Step 3: Move the text into the skill**, unchanged. `code-reviewer.md` keeps everything that is its own (relative paths, one cause once, "Checks", "Read first") and points to the loaded text; if it is not loaded, the agent says so.
- [ ] **Step 4: Write the agent** from the design's section on it, at most 80 lines: input; the five steps of work; the break, with the exact command of Task 1, one or two mutants, `--seconds` a few times the normal length, at most four test runs in all; a different HEAD means no break; the check of fixes; the report. The severities `question` go under "Cannot verify". Its description says that it reviews one finished task before the next begins, and that it is no review before a merge.
- [ ] **Step 5: README of change-review**: a section "The review of one task": what it is given, how it differs from the branch review (the table of the design, shortened), that it works in the project folder and what this means for a running server or watcher, what the hook refuses and that this is no sandbox, the limit with evidence-tests from Task 1. Leave the cost to Task 5.
- [ ] **Step 6: Run** all tests of change-review and `claude plugin validate .`. Expected: `ok`, valid.
- [ ] **Step 7: Commit** "Review one task right after it is built".

### Task 4: stage-link names the reviewer

**Files:**
- Modify: `plugins/stage-link/scripts/StageLink/Stages.pm` (the entry `build`), `plugins/stage-link/README.md`, `plugins/stage-link/.claude-plugin/plugin.json`
- Test: `plugins/stage-link/tests/begin.t`, `plugins/stage-link/tests/list.t`

**Interfaces:**
- Consumes: the agent type and input lines of Task 3.

- [ ] **Step 1: Write the failing tests**:
  - `begin.t`: the text for `superpowers:subagent-driven-development` holds `change-review:task-reviewer`; without change-review it does not; the text for an agent that builds a part does not; no `{...}` stays unfilled;
  - `list.t`: when change-review is beside it, `agents/task-reviewer.md` exists there and holds every input line that the text names; with `SUPERPOWERS_DIR`, `task-reviewer-prompt.md` holds `Critical`, `Important`, `Minor`, `Spec Compliance` and `Task quality`.
- [ ] **Step 2: Run both.** Expected: FAIL.
- [ ] **Step 3: Add to `build`, before the line on the proof**, one `[with => 'change-review', ...]` line with this text:

  "Where the skill has each task reviewed, the agent change-review:task-reviewer does it, unless the project names a reviewer of its own; if there is no such agent here, the skill's own reviewer stays. Its prompt is these lines and not the skill's template, which forbids what this agent does: `Folder:` (where the task was built), `Task:`, `Report:` and `Diff:` (the files), `Commits: BASE..HEAD`, `Constraints:` (word for word from the plan). Its blocker, major and minor are Critical, Important and Minor there. Fixes are checked by a new run of the same agent, with `Findings:` as one more line: never by the builder, and never by continuing the earlier reviewer. The model is chosen as the skill says."
- [ ] **Step 4: README of stage-link**: in "The stages" one point about the review of each task inside the build, that it is no stage and leaves no record; in the table "What is guaranteed and what is text" it stands under text. Version 0.2.0. Correct the measured length of the texts if it no longer holds.
- [ ] **Step 5: Run** all tests of stage-link, with `SUPERPOWERS_DIR` naming the installed copy. Expected: `ok`.
- [ ] **Step 6: Commit** "Name the reviewer of single tasks when the build begins".

### Task 5: A real run

**Files:**
- Modify: `plugins/change-review/README.md` (section "What it costs"), and the files of Tasks 1-4 only where the run shows a defect

- [ ] **Step 1: Build an invented project** in the temporary folder, outside this repository: a small price module with tests, a task file, a builder's report, two commits. Prepare three cases: a clean task; the same task with one planted wrong result, one weak test that survives an off-by-one and one untrue comment; the fixes of these.
- [ ] **Step 2: Run the agent once for each** with `claude -p --plugin-dir plugins/change-review --setting-sources project --output-format json`, and let the main session only start `change-review:task-reviewer` with the input lines. Stop above $3 in all.
- [ ] **Step 3: Check by hand and by script**: both verdicts are there every time; the clean task is Approved; the three planted defects are found; the fixes are ADDRESSED; the common severities were loaded; `mutate.pl` ran; `git status --porcelain` and the hash of every file are as before; nothing is left in the data folder except locks.
- [ ] **Step 4: Repair what the run shows**, with a test where a test can hold it, and repeat the failed case only.
- [ ] **Step 5: Write the measured cost and time** into the README, with the model, and commit "Say what the review of a task costs".

## After the tasks

1. The trial of the design: by the session that leads the work, not by a builder. Its material and results stay outside this repository.
2. The proof of Task 2, then the review of the whole branch.
3. A search of the diff and the commit messages for private data before every push; then a pull request, merged only after the user's yes.
