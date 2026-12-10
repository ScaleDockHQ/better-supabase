---
"better-supabase": minor
---

Deals, tasks and initiatives name their hard delete `purge`, as every other record with an archive does. The old names stay for one minor release as deprecated aliases, and each alias records the old event next to the new one, so no subscriber goes silent.

| Old                                                         | New                                                           |
| ----------------------------------------------------------- | ------------------------------------------------------------- |
| `deals.remove(id)`, SQL `delete_deal`                       | `deals.purge(id)`, SQL `purge_deal`                           |
| `tasks.remove(id)`, `tasks.remove(ids)`                     | `tasks.purge(id)`, `tasks.purge(ids)`                         |
| SQL `delete_task`, `delete_tasks`                           | SQL `purge_task`, `purge_tasks`                               |
| `tasks.bulk(ids, "remove")`                                 | `tasks.bulk(ids, "purge")`                                    |
| SQL `remove_initiative`                                     | SQL `purge_initiative`, client `projects.purgeInitiative(id)` |
| events `deal.deleted`, `task.deleted`, `initiative.deleted` | events `deal.purged`, `task.purged`, `initiative.purged`      |

The `purge` key falls back to the key the delete used, so no role changes. A task `create` whose custom value is refused now removes the row with `purge_task` and records only `task.purged`.

The projects block gains `archiveInitiative`, `restoreInitiative` and `purgeInitiative`. Shift templates, the medication catalog, compliance policies and accounting accounts now record `<entity>.archived` and `<entity>.restored`, and an archive or restore that changes nothing records nothing. Regenerate the typed clients and run `better-supabase upgrade` to pick up the new functions.
