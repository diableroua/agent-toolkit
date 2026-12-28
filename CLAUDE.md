# agent-toolkit

A public marketplace of plugins for Claude Code. How to develop and test: `README.md`, "Develop".

- What a plugin does and its known limits: its README and the headers of its scripts. Designs and plans since the end of 2026: `docs/superpowers/`.
- Tests of one file: `perl plugins/NAME/tests/FILE.t`. All of change-review take over ten minutes on a busy Windows computer, so run them in the background. One part of its task rules: `perl plugins/change-review/tests/task-rules.t WORD`, with a word from the name of the part.
- Copies that tests hold equal, so change both: `mutate.pl` in evidence-tests and change-review, `Shell.pm` in change-review and stage-link.
- The plugins are for any project: no names, paths, addresses or transcripts of the projects of a user in files, commit messages or pull requests. Search for them before every push.
