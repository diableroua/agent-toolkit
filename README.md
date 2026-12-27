# agent-toolkit

A marketplace of plugins for [Claude Code](https://code.claude.com/docs) that keep coding agents honest.

| Plugin | What it does |
| :- | :- |
| [change-review](plugins/change-review/README.md) | Independent review of a change before it is merged, and a quick one of a single task right after it is built |
| [agent-retro](plugins/agent-retro/README.md) | A look back at the work with agents: its cost, what went wrong more than once, and a few changes worth trying |
| [evidence-tests](plugins/evidence-tests/README.md) | Tests that are tied to a stated rule and shown to fail when it is broken: writes them, or audits the ones you have |
| [spec-sync](plugins/spec-sync/README.md) | Compares a whole project with what the user wanted: the first documents, the decisions on the way, the spec and the code |
| [stage-link](plugins/stage-link/README.md) | One process of development from [Superpowers](https://github.com/obra/superpowers) and these plugins, in the projects that choose it |

## Install

```bash
claude plugin marketplace add diableroua/agent-toolkit
claude plugin install change-review@diableroua-agent-toolkit
claude plugin install agent-retro@diableroua-agent-toolkit
claude plugin install evidence-tests@diableroua-agent-toolkit
claude plugin install spec-sync@diableroua-agent-toolkit
claude plugin install stage-link@diableroua-agent-toolkit
```

To try a plugin from a clone for one session: `claude --plugin-dir plugins/change-review`.

## Develop

Each plugin is a folder in `plugins/` with its own README and tests, and an entry in `.claude-plugin/marketplace.json`.

```bash
claude plugin validate .
perl plugins/change-review/tests/run.pl
perl plugins/agent-retro/tests/run.pl
perl plugins/evidence-tests/tests/run.pl
perl plugins/spec-sync/tests/run.pl
perl plugins/stage-link/tests/run.pl
```

Raise the version in `plugin.json` with every change of a plugin: an installed plugin is updated only when it differs.
