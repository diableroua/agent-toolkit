---
name: findings
description: The form of a finding and the meaning of its severity, loaded by the reviewing agents of change-review. To have a change reviewed, use change-review:review instead.
user-invocable: false
---

# How to write a finding

One entry per defect, the worst first:

`severity | file:line | what breaks | when: the input or steps, and the wrong result | fix in one line | ran or read`

`ran` means that you executed the failure in this review and saw the wrong result.

- **blocker**: wrong results, lost data, a security hole or a crash in ordinary use.
- **major**: the same in a less usual case, a broken contract or project rule, a false statement that someone will act on, important behaviour without a test.
- **minor**: worth fixing, does little harm today.
- **question**: you could not show the failure; say what would settle it.
