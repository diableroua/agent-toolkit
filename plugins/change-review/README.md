# change-review

Reviews a change before it is merged, in any git project and language. A smaller review looks at [one task](#the-review-of-one-task) right after it is built.

The session that wrote a change is a poor judge of it: it knows what it meant, and it tells the reviewer. Here a script gathers the material and separate agents judge it:

1. The **code reviewer** gets the diff, the code, the project rules and the history of the replaced lines. It is not told what the change is for. It runs the project's code in a copy, and its report says what it ran and what it only read. In a second copy it breaks the most important new behaviour on purpose and reports the wrong versions that no test notices. A large change (over 400 changed lines or 25 files) gets two of them: one follows data and time, the other the user and the edges.
2. The **request checker** gets your own messages, word for word, and the diff. Beside a short or numbered answer ("2 - fix it") it also gets what Claude had written before it, up to 3,000 characters, marked as Claude's words. It reports what you asked for and did not get, and what changed without being asked. A spec or a plan in the project counts too, below your own words: one that you name in a message, one with a usual name (`docs/spec.md`, `plans/refunds.md`) that the change touches, and the others with such names when there are at most five.
3. The **verifier** tries to refute every serious finding that the reviewer did not see fail, by building the failure or following the path. Refuted findings are dropped, unproved ones become questions.

You get one numbered list in your language and choose what to fix. Only that is fixed, and then the fixes alone are checked. If you have said beforehand what to fix, it does not stop to ask.

## Use

```text
/change-review:review                 the current branch since it left the default branch
/change-review:review uncommitted     uncommitted changes, new files included
/change-review:review A..B            a commit range
/change-review:review some-branch     a branch that is not checked out
/change-review:review #12             a GitHub pull request
/change-review:review #12 --comment   the same, then the findings you choose as inline comments
/change-review:review fix blockers and majors, list the rest
                                      without a question in between
```

Claude also offers a review at the end of a piece of work and before a merge.

### The question before a merge

A hook looks at `git merge`, `git push` and `gh pr merge` when Claude runs them. If commits without a passed review would reach the default branch, it asks you to confirm. A review counts for the reviewed commits and for the same files under another hash, so a squash or a better commit message needs no new review.

- With permissions bypassed the question still comes.
- Where nobody can answer, as in `claude -p`, Claude Code turns the question into a refusal. Set the environment variable `CHANGE_REVIEW_GUARD=off` for such runs.
- It does not see git aliases, scripts that merge, or commands that you type in your own terminal. It is a reminder, not a protection: for that use branch protection on the server.

## The review of one task

The agent `change-review:task-reviewer` looks at one task of a larger piece of work before the next one begins. It does not replace the review before a merge:

| | One task | The whole change |
| :- | :- | :- |
| When | after each task | before a merge |
| Agents | one | two to four |
| Knows | the task, the builder's report, the diff | the diff and the code; your request goes to a separate agent |
| Works in | the project folder | copies of it |
| Leaves | its report only | a record that the question before a merge reads |

Claude or another process starts it with these lines. You can ask for it with the same:

```text
Folder: the folder where the task was built, also another worktree
Task: the file with the task
Report: the file with the builder's report
Diff: the file with the diff
Commits: BASE..HEAD
Constraints: what else binds the task
```

It says whether the task is done as asked and lists the defects, with the severities of the other review. The task is checked too: where it orders something that gives a wrong result or contradicts the design or the rules of the project, that is a finding, marked `ordered by the task`. The agent lists what now behaves differently, and looks for the places outside the diff that this reaches, the moments and inputs in which it goes wrong, what a user then sees, and texts that are not true any more. What reading leaves open it is told to try with the real code and invented data, in a script outside the project, but only when the last commit of the task is the one checked out in the folder. It names what it left unchecked.

Last, under the same condition and only if the task changes behaviour and has tests that run, it breaks the most important new behaviour in one or two ways and reports what no test notices. With `Findings:` and the diff of the fixes, a new run checks these.

**It works in your folder.** `scripts/mutate.pl` replaces a piece of one file, runs the nearest tests and puts the file back byte for byte. For these seconds the file is wrong: a development server or a watcher that runs from the folder picks it up, and so would a commit. Do not edit the file meanwhile. An edit is kept, but then you have to take the wrong version out yourself. Only a file that is committed and unchanged is broken, so git has the original too.

**If a run is stopped**, it puts the file back itself where it can. Otherwise a hook does when an agent, a turn or the session ends, when you interrupt with Esc, and when the next session starts. The original is kept in the plugin's data folder until then. If the file holds something else than the wrong version, it stays as it is, and you are told where both versions are. By hand: `perl scripts/mutate.pl --data FOLDER --recover --stop all`, where `FOLDER` is the one in `~/.claude/plugins/data/` whose name begins with `change-review`.

**What it may run.** A hook of its own lets it read, run the tests and checks of the project, also through a package manager, and run scripts of its own from the temporary folder. It refuses git commands that change something, common network, container and service programs, installing, publishing, tools that may be fetched first (`npx` without `--no`), writing, moving and deleting in the project, and formatters and fixers called so that they rewrite files. This is not a sandbox either: the hook reads the command, not what a test or a package script does. A script `format` that writes is not seen; the agent is told not to run such ones. Other examples of what is not seen: files written by `sort -o`, `tar`, `unzip` or `find -fprint`, `cargo clean`, `make install`, `npm login`, `npm pkg set`, installers of other tools such as `mvn install` or `dotnet add package`, what `cmd /c` runs, a formatter called through a script runner with a short option (`yarn run prettier -w .`), a command behind rare or joined options (`npm --loglevel silent exec`, `sudo -nu root`), a script given to a shell as a here-document or a `$(...)` in the text of one, a `cd` that never happens, as in `false && cd X; rm y`, and environment variables that make a test update its snapshots. Comparisons behind `&&` or in parentheses inside `[[ ]]`, and arithmetic with parentheses, quotes or a `${...}` in it, may be refused though harmless.

**Not together with evidence-tests.** That plugin breaks code with a copy of the same script and a data folder of its own. The two do not see each other's runs, so do not start a proof and a task review in one folder at the same time.

## Requirements

Git, and Perl 5.14 or later with its standard modules. Perl comes with macOS, with Git for Windows and with git on most Linux distributions; Claude Code itself no longer brings Node.js. Minimal Linux images may need the packages `perl` and, on Fedora, `perl-JSON-PP`. Pull requests need the [GitHub CLI](https://cli.github.com), signed in.

On Windows, Claude Code has to find Git Bash.

## How far the independence goes

This too is about the review before a merge. The reviewer of one task is told what the task is and what the builder says about it.

- The prompts of the reviewers and the request checker hold a path and at most one of two fixed focus lines. A hook refuses a prompt with anything added.
- The request and the code material are in separate folders with random names.
- Claude Code itself shows every agent the subjects of the last few commits. The code reviewer is told to ignore them. To remove them, set [`includeGitInstructions`](https://code.claude.com/docs/en/settings-reference#includegitinstructions) to `false`.
- The main session merges duplicates, passes findings to the verifier and writes the list. It is told not to judge them, but nothing enforces that.
- A review finds mistakes, it does not prove their absence. Text in a diff can try to influence an agent; the agents are told to treat it as data.

## Running the code

This is about the review before a merge; for the other one see [above](#the-review-of-one-task). The code reviewer and the verifier have a shell, because time, order and limits show best when the code runs.

- They work in copies of the reviewed files in the temporary folder, without the git history. Installed dependencies (`node_modules`, `.venv`, `venv`, `vendor`) are copied too, because package managers and test tools write into them even when they only run something. No link in a copy leads into the project, and launchers and state files that name the project are changed to name the copy. Links to packages outside the project are left out. Above 120,000 files or 3 GB, or on a nearly full disk, the dependencies stay behind and the agents run only what works without them. Ignored files, such as `.env` or a local database, are not in the copy. A repository of more than 20,000 files is not copied: then they only read.
- A hook refuses commands outside the copy, git, common network, container and service programs, installing, publishing, deleting, and writing into dependencies. It also refuses `pnpm`, `yarn`, `poetry run`, `uv run` and others that may install before they run a tool; the agents call the tool itself. The agents are told not to start the program as a user would and to use invented data.
- The script remembers the size and time of every dependency file, the target of every link at every depth, and the content of the project's other files, except ignored ones, and compares at the end. A file or link that names a copy proves damage: the review then says so first, names the files and the repair (remove the dependency folders, links first, and install again), and cannot be recorded as passed. If the dependencies changed without that sign, you are asked whether you installed something. Your own edits meanwhile are only mentioned.
- **This is not a sandbox.** The hook reads the command, not what a script does. A test of the changed code runs with your rights, as when you run it yourself: it can write anywhere you can, if it names the place. Do not review code this way that you would not run. For a stranger's pull request use a container, or Claude Code's [sandbox](https://code.claude.com/docs/en/sandboxing).
- Unless your permission mode allows it, Claude Code asks you about these commands as about any other.

## What it costs

Each agent starts with about ten thousand tokens and reads what it needs. The verifier starts only for serious findings that no reviewer has seen fail. With Opus, one code reviewer cost $0.15 to $0.53 and took one to two minutes on invented changes of 230 to 660 lines in small projects; a large change needs two. A big codebase costs more. For a small change (up to 60 changed lines in up to 3 files, lock files not counted) the request check stays with the diff and uses a smaller model.

The review of one task is a single agent. With Opus at high effort, four tasks of about 330 to 2,200 changed lines in a TypeScript workspace cost $1.00 to $1.14 each and took 131 to 195 seconds. Small tasks and smaller models were measured only before the agent was told to look harder: a task of about 90 to 100 changed lines in a small project cost $0.06 to $0.13 with Sonnet and $0.27 with Opus, and the check of its fixes $0.13 with Sonnet. Expect more now. The small session that started the agent is included in all of these. Here too a big codebase costs more, and slow tests take more time: the agent is told to use at most four test runs for the break, but nothing enforces that, the check of the fixes above took five, and it may run single tests besides.

On Windows, copying a workspace with 30,000 dependency files (600 MB) took about a minute, and the comparison at the end ten seconds. Changes of documents alone skip the copying, not the comparison.

## What it reads and writes

- **Reads**: the repository; the session transcripts of this project in `~/.claude/projects`, from which it takes what you wrote and the words of Claude that your short answers reply to; for a pull request also its description and linked issues, through `gh`. The review of one task reads the files that it is given and the project. When any agent ends, a hook reads the transcript of that agent, to know whether a test run with a broken file belongs to it.
- **Writes**: material into a temporary folder, deleted by a later review after two days; `change-review/reviews.tsv` inside the git directory. Nothing is added to the project. The review of one task changes a file of the project for the time of a test run and puts it back. Meanwhile the original and the wrong version are in the plugin's data folder in `~/.claude/plugins/data`, where small lock files stay; scripts of the agent go into the temporary folder and are not deleted by the plugin. Tests write what they always write. For uncommitted changes git stores the file contents as loose objects, which it removes in time; for a pull request it fetches the commits.
- **Sends**: nothing by itself. What the agents read goes to the model, as everything in a session does. Comments go to GitHub only when you ask.

A file name with a line end or another control character is shown in quotes, as git does, and a spec or a plan with such a name is left out with a note: it could pass for words of yours.

Transcripts are not a documented format. When the script does not understand them it says so, and the change is reviewed without the request. It cannot see requests made on another computer, on claude.ai, or in sessions that Claude Code has already deleted (30 days by default).

## Tests

`perl tests/run.pl` uses temporary repositories and invented transcripts. With pnpm installed, one of them lets pnpm relink the packages in a copy and compares the project byte for byte. The dependency tests run again in a temporary folder with a second name. All of it takes five to eight minutes on Windows, where starting git is slow.
