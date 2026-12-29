---
from: "0.130"
to: "0.131"
breaking:
  retire-lifecycle-tag: "The @bsb lifecycle table tag is retired: an on=pipelines tag binds a table to the pipelines block."
codemods: []
---

# 0.130 to 0.131

## retire-lifecycle-tag

For apps with a `lifecycle` tag in a table comment. Search
`supabase/schemas` for `@bsb` comments with `lifecycle stage=`. The
`data-lifecycle` tag is another tag and does not change.

The tag never held the categories the `pipelines` block requires, so there is
no value to copy: decide them with the owner of the table. Each category maps
to `open`, `success` or `failure`, and at least one is `open`. `stage` and
`pipeline` are column names of the table and default to `stage_id` and
`pipeline_id`.

```sql
-- Before
comment on table public.deals is '@bsb subject type=deal; lifecycle stage=stage_id pipeline=pipeline_id';

-- Now
comment on table public.deals is '@bsb subject type=deal; on=pipelines stage=stage_id pipeline=pipeline_id categories.qualified=open categories.won=success categories.lost=failure';
```

If `blocks.pipelines.on` in the config already has an entry for the record
type, that entry wins: remove the `lifecycle` tag and add nothing. Do the same
when the binding needs `status`, `stages` or `brands`, which only the config
holds.

Then run `better-supabase upgrade`, and generate and apply a migration. The
migration adds the pipelines triggers to the table, so the two columns have to
exist. Doctor BS703 reports a `lifecycle` tag that is left.

Code that imports `TABLE_FEATURES` or `TableFeature` from
`better-supabase/sql` no longer finds `lifecycle` there.
