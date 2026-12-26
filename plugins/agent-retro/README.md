# agent-retro

Looks back at how you and your agents worked on a project, from the session history on this computer, and proposes at most three changes worth trying.

```text
/agent-retro:retro                                          since the last retro, or all the history there is
/agent-retro:retro --since 2026-01-01 --until 2026-01-31    a range, days of your time zone, both included
/agent-retro:retro --all                                    everything again
```

1. **A script measures**: sessions, messages, tokens and cost by model and by agent type; the costliest messages and agent runs; how often an agent was sent back; interruptions, refused calls and your messages, as candidates for corrections; failures that came more than once; large outputs; contexts that fell out of the cache; compactions; skills and agent types that were used, and those offered but never used. Every entry has its place in the history.
2. **Claude looks** at the few places that matter and gives up to three pieces of advice, each with evidence, the exact text of the change and a sign that it helped. Thin evidence gives less advice, or none. There are no scores and no grades.
3. **One piece becomes an experiment** with a measure. The next retro begins with it, says so when it did not help, and shows what else changed meanwhile.

It proposes and you decide: it changes no prompt, guide or setting by itself.

## The suggestion

After 10 merges since the last retro Claude is told, once, that it may offer one. A hook counts them when a session starts and after `git merge` or `gh pr merge`: merge commits of `main`, `master`, `trunk` or the remote's default branch, and commits whose subject ends like a squashed pull request, `(#12)`. Fast-forward merges cannot be seen. The first count starts when the plugin comes to the project. Change the number with `merges` in `/config`; 0 switches it off.

## How far to trust the numbers

- **One reply is counted once**, though the history repeats its usage on several lines, and continued, resumed or forked sessions repeat whole messages.
- **Cost is an estimate** at the list prices in [prices.json](prices.json), with the date and the source. With a subscription it is a measure of use, not a bill. A model that is not in the file is shown as unknown and never as zero.
- Claude Code does not write everything into the history: titles, permission checks, the making of a compaction and search fees are missing, so the real cost is somewhat higher.
- "Sent back" means that the main session wrote to an agent that had finished. A review doing its job looks the same. This and the cost of skills rest on marks that older versions of Claude Code did not write.
- "Never used" means: was offered in the period, and the history shows no use.
- What an hour's cache would have cost assumes that the same work is done in the same way.
- The sizes of large outputs are bytes divided by four, a rough count of tokens.
- A session belongs to the project when it started in one of its git worktrees. A session started in a worktree outside the project that has been removed since is not found.
- The history is not a documented format, and Claude Code deletes it, after 30 days by default. When a file is not understood, the summary says so.

## Privacy

- The scripts send nothing anywhere. What Claude reads in a retro, the summary with short quotes and the places it opens, goes to the model like everything else in a session.
- Reports and numbers are kept in the plugin's data folder, `~/.claude/plugins/data/`, one folder for each project, and never in the project. The numbers hold names of models and agent types and no other text of the history; a report holds what Claude wrote. Uninstalling the plugin deletes them, unless you add `--keep-data`.
- Things that look like keys, tokens or passwords are masked in quotes and in reports. This goes by their looks and can miss one.
- The skill treats the history as data, and the scripts mark every line of it, but no prompt can exclude that a text in it influences the model. So read a proposed change before you accept it.

## Requirements

Perl 5.14 or later and git, as for [change-review](../change-review/README.md#requirements). Hundreds of megabytes of history take well under a minute.

`perl tests/run.pl` uses invented histories and takes under a minute.
