# spec-sync

Looks at a whole project at the end of a stage: does the result match what you wanted, and do the documents tell the truth? [change-review](../change-review/README.md) looks at one change; this looks at everything since the first idea.

```bash
claude plugin marketplace add diableroua/agent-toolkit
claude plugin install spec-sync@diableroua-agent-toolkit
```

```text
/spec-sync:compare                                   finds the first documents, the spec and the plan itself
/spec-sync:compare idea.pdf docs/spec.md             or takes those you name
/spec-sync:compare --since 2026-01-31                only the messages from a day on
/spec-sync:document                                  writes or updates the final documentation
```

## compare

1. **A script gathers what you wanted**, in time order: the first documents, also PDF, and from the session history on this computer your messages, your answers to questions, plans you approved and your reasons when you refused a call. Beside a message stand the words of Claude that it answers, so "yes, 2" keeps its item 2, and after them what Claude said in the turns before, the older ones shortened. Every line is marked: yours, Claude's, or from a document or a paste. What had to be cut is marked and named, so that you can give it whole.
2. **An agent that has seen neither the spec nor the code** writes requirements with checks from this alone, each with its sources and days. A later decision replaces an earlier one, so a difference from your first document is no fault if you changed your mind.
3. **Other agents compare**: one or more hold each requirement against the spec, the plan and the code; one goes the other way and looks for what nobody asked for, what only the spec promises, and sources that contradict each other. What only running can show is run by the main session if it is safe, otherwise it stays "cannot be checked". Nobody guesses about databases, ports or production.
4. **Another agent tries to refute** every serious finding. A script chooses which ones, not the main session.
5. **You get the differences** in four groups: decided on the way but missing in the spec; in the spec but absent or different in the project; done though nobody asked; sources that contradict each other. Each has evidence and a recommendation, and you choose: change the documents, change the project, drop it, discuss. Many small ones come as bundles.
6. **After your answer**, and not before, the spec and plan are corrected, tasks are written, and each decision goes into a journal in the project: what, when, why, and what it replaces. A script finds, in every document that was changed, what repeats eight words in a row of your messages, of pasted text or of a document that is not in the repository, and what looks like a key. If the project has no place for decisions, the journal is `docs/decisions.md`.

The journal also serves the next comparison, as Claude Code deletes its history, after 30 days by default.

## document

Writes how to start, the architecture, the stack and why it was chosen, the path of the data, details of the implementation and limits, or corrects the documentation that is there. What is built comes from the code. Why comes from the journal, and where it records no reason, the document says so. A script checks that every file, line, name and heading it points to exists, and that it names the commit it describes. It does not look into commands and examples. The default is Markdown in the project; an artifact or a doc if you ask for one and the tools are there.

Both skills work alone. `compare` needs a history or a first document; `document` needs the code and is better with a journal.

## How far the independence goes

- The agents get only prompts that the scripts print. A hook refuses any other, so the main session, which took part in the work, cannot add its view.
- A hook keeps every report word for word when the agent ends, before the main session sees it. `reports.md` in the folder of the run is for you.
- **The writer of the requirements** has one tool, for reading files, and starts without the project's instructions. Claude Code offers no way to lock such an agent out of the project, so a script reads its transcript afterwards: if it opened anything but the intent, did not see every line of it, got a second message, or had its context replaced by a summary, its requirements do not count and the comparison does not go on. Of a PDF only the opening is proved, not each page.
- **Blind means blind to the code and the spec, not to what was discussed.** Answers mean nothing without their questions, so the writer reads Claude's words before your messages, and these can tell what was built. In one real history there were about seven of Claude's words for each of yours. `gather.pl` prints the sizes. The writer is told that they count only as far as you accepted them.
- **What cannot be guaranteed**: Claude Code shows every agent the subjects of the last commits, the names of changed files and the name of the folder. The script notes that. Set [`includeGitInstructions`](https://code.claude.com/docs/en/settings-reference#includegitinstructions) to `false` to remove the commits. And all agents are the same kind of model, with the same blind spots.
- The main session still chooses which documents are "first", runs the checks, writes the list and may weigh it wrongly. Compare it with `reports.md` when something surprises you.

## Who said what

The history does not always tell who typed a message.

- Messages of agents, of Claude Code itself, and summaries of long sessions are left out. Resumed and forked sessions repeat messages; each counts once.
- A message that came through another program is used and marked: it can be your chat application or a script.
- If one agent types into the terminal of another session, that looks like you. The script lists the sessions with their first words; `--without SESSION` leaves one out.
- Your answers, approvals and refusals through a tool count only from the tools that ask you. A file or a command that prints the same words does not pass for you.
- When you go back to an earlier point of a conversation, what you leave stays in the history. It is marked and is no decision. Forks, summaries and two windows in one session are told apart from this; of two windows that began at the same point, only once Claude goes on in the first. If you leave a fork or a session unfinished, nothing shows that, and its messages count.
- Sessions in a removed folder with the project's name, in a folder above it and in a separate repository inside it are named and not read, until you add them with `--also DIR`.
- Pasted text is marked only when Claude Code marked it.
- It cannot see what you said on another computer, on claude.ai or in a history that is deleted. It compares the first day of the history with the first commit and tells you of the gap. Give an exported conversation as a document to fill it.
- Of a document in git the first version counts, as agents may have changed it since. Its day is that of the commit: if you wrote it earlier, give the day with `--doc FILE=DAY`, or it overrides what you said before the commit. The script tells you when this can be so.

## Privacy

- The scripts send nothing anywhere. What the agents read goes to the model, like everything in a session. In the turn that runs `compare`, web search and web fetch are off.
- The gathered intent, the reports and your answers are kept in the plugin's data folder in `~/.claude/plugins/data/`, one folder for each project, never in the project. **They hold your messages.** A new comparison deletes those of the same project that are older than 30 days. Delete the others there when you no longer need them; uninstalling the plugin does so too, unless you add `--keep-data`.
- Things that look like keys, tokens or passwords are masked in everything that is kept. This goes by their looks and can miss one. A PDF that cannot be turned into text is copied as it is.
- The history and the documents are treated as data. No prompt can exclude that a text in them influences a model, but the agents can only read, and every finding names its evidence.

## Requirements

Perl 5.14 or later and git, as for [change-review](../change-review/README.md#requirements). For PDF `pdftotext` is best: Git for Windows brings it, elsewhere it is in `poppler-utils` or `poppler`. Without it the agent reads the pages itself, up to ten, and more only with `pdftoppm`.

The skills allow their own scripts without a question until your next message, but before the gathering script reads a file, a session or the history of a folder outside the project, Claude Code asks you. After it, when you have given your decisions, Claude Code asks about them as about any other command.

## What it costs

With Opus, a comparison of an invented project of 15 files and 13 messages cost $1.22 and took three and a half minutes; writing the documentation cost $0.41. The writer alone read an invented history of 280 messages for $0.41 and $0.68 in two runs. A real project costs more: there is one more agent for every 15 requirements, and each reads the code it needs.

On that small project Claude without this plugin found the same differences for $0.36, so for a small project with a short history a plain request is enough. That this pays on a large project, whose history no longer fits into one look, is an expectation and has not been measured. What it gives in any case: the judgement does not come from the session that did the work.

## Tests

`perl tests/run.pl` uses invented projects and histories and takes one to two minutes.
