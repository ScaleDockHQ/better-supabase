# Role-bound database

`better-supabase/database` needs a database URL and runs on the server only.

```ts
import {
  createDatabase,
  and,
  count,
  desc,
  eq,
  sql,
} from "better-supabase/database";
import { createPostgres } from "better-supabase/postgres";

const database = createDatabase(betterSupabase, { postgres: createPostgres() });
const db = database.as(claims);
```

- Bind a role first. `database.as(claims)` trusts the claims, so pass only
  claims from a verified token, never from a request body. `asAnon()` is a
  signed-out visitor. `asService()` bypasses RLS: use it for work no user owns.
- `db.customers.list()` and the other repository methods are unchanged. Reach
  for `db.$sql` when they can't express the query: a join on something other
  than a relation, a report, a `with` query, a union.
- Finish a read with `.all()` or `.first()` and a write with `.run()`. All
  return a `Result`. An update or delete needs `.where()` or `.allowAll()`.

```ts
const result = await db.$sql
  .from("customers", { as: "c" })
  .leftJoin("notes", (t) => eq(t.notes.customerId, t.c.id))
  .select((t) => ({ name: t.c.name, notes: count(t.notes.id) }))
  .where((t) => eq(t.c.status, "active"))
  .groupBy((t) => t.c.name)
  .orderBy((_t, output) => desc(output.notes))
  .limit(20)
  .all();
```

- Plugins scope every table in the statement: tenant filters, soft deletes and
  stamps apply as on a repository. Lift one per table with its option, such as
  `from("customers", { withDeleted: true })`.
- For SQL the builder lacks, put a `` sql`...` `` fragment in a column or a
  condition. Interpolated values become parameters. Never build the text by
  joining strings; quote a dynamic name with `identifier()`.
- `db.$sql.raw(statement)` is refused when a plugin filters rows. Add the
  tenant and deleted filters by hand, then pass `{ unscoped: true }`.
- `.stream({ batchSize, signal })` reads a large result in a `for await` loop.
  It throws a `DbException` on failure and holds a connection until the loop
  ends.
- `db.$transaction(async (tx) => ...)` rolls back when the callback throws or
  returns a failed `Result`. Use `tx`, not `db`, inside it, and await every
  statement. Nested calls are savepoints; wrap a statement that may fail in one.
- Over PostgREST (`createDatabase(betterSupabase, { client })`) only the
  repositories exist.

Full page: https://bettersupabase.com/docs/repository/database.
