# agent-toolkit

A marketplace of plugins for [Claude Code](https://code.claude.com/docs) that keep coding agents honest.

| Plugin | What it does |
| :- | :- |
| [change-review](plugins/change-review/README.md) | Independent review of a change before it is merged |

## Install

```bash
claude plugin marketplace add diableroua/agent-toolkit
claude plugin install change-review@diableroua-agent-toolkit
```

To try a plugin from a clone for one session: `claude --plugin-dir plugins/change-review`.

## Develop

Each plugin is a folder in `plugins/` with its own README and tests, and an entry in `.claude-plugin/marketplace.json`.

```bash
claude plugin validate .
perl plugins/change-review/tests/run.pl
```

Raise the version in `plugin.json` with every change of a plugin: an installed plugin is updated only when it differs.
