---
"better-supabase": minor
---

`numbering` takes priority-ordered rules. An entity with `rules: true` numbers a row by the first enabled `number_rules` row of its tenant whose legal entity scope and column conditions match, with a pattern such as `A-{YYYY}-#####` (`{YYYY}`, `{MM}`, `#####` and `{field:column}`), else by its own `format`. Each rule keeps its own gapless counters per legal entity and period. Manage them with the service-only `put_number_rule` and `delete_number_rule`. New hint codes: `NUMBER_RULE_INVALID` and `NUMBER_RULE_FIELD_INVALID`.
