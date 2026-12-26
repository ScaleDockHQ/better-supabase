---
"better-supabase": minor
---

The shipped Agent Skills say which release they describe, and an agent can walk an upgrade step by step.

- Each skill has `metadata.library_version` in its frontmatter and starts with a check against the installed package.
- `better-supabase skills install` syncs existing copies. It prints the version each copy came from and went to (`from`, `to` and `status` in `data.skills` with `--json`), and removes a file the release no longer ships when an earlier install wrote it and nobody changed it. It keeps that record in `.better-supabase.json` in each skill folder; commit it with the skill.
- Without `--for`, `skills install` now updates the folders that hold a copy and the ones in `skills.agents`. It looks for agent folders only when there are neither. To add skills for another agent later, pass `--for`.
- `skills list` shows the shipped version and the version of each installed copy, and takes `--global`.
- `better-supabase skills steps --from 0.114.0` lists what an app has to change between two versions, with a file of instructions per release. The steps go back to 0.98 and ship in the `better-supabase` skill.
- Doctor BS653 warns when an installed skill copy is from another release.
