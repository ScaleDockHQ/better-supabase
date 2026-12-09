import { describe, expect, it } from "vitest";

import type { DoctorContext } from "../../../src/cli/doctor/rules.ts";
import type {
  Catalog,
  CatalogPolicy,
  CatalogTable,
  ExtrasFunction,
  Snapshot,
} from "../../../src/cli/introspect/types.ts";

import { parseSnapshot } from "../../../src/cli/commands/snapshot.ts";
import { RULES, runRules } from "../../../src/cli/doctor/rules.ts";
import { toCatalog } from "../../../src/cli/introspect/catalog.ts";
import { fromCatalog } from "../../../src/cli/introspect/from-catalog.ts";
import { resolveConfig } from "../../../src/config/index.ts";
import { moduleSnapshotFixture as fixture } from "../fixtures/library.ts";

const base = await parseSnapshot(fixture);

function snapshot(change: (tables: CatalogTable[]) => void): Snapshot {
  const copy = structuredClone(toCatalog(base)) as {
    -readonly [K in keyof Catalog]: Catalog[K];
  };

  change(copy.tables as CatalogTable[]);

  return fromCatalog(copy);
}

const table = (tables: CatalogTable[], name: string) =>
  tables.find((entry) => entry.name === name)! as {
    -readonly [K in keyof CatalogTable]: CatalogTable[K];
  };

const context = (
  snap: Snapshot,
  extra: Partial<DoctorContext> = {},
): DoctorContext => ({
  config: resolveConfig(
    { auth: { tenant: { column: "organization_id" } } },
    "/project",
  ),
  snapshot: snap,
  configToml: undefined,
  envFiles: [],
  gitignore: "",
  sources: [],
  ...extra,
});

const run = (ctx: DoctorContext, code: string) =>
  runRules(
    ctx,
    RULES.filter((rule) => rule.code === code),
  );

const policy = (overrides: Partial<CatalogPolicy>): CatalogPolicy => ({
  name: "notes_extra",
  command: "select",
  roles: ["authenticated"],
  permissive: true,
  using: "true",
  check: null,
  functions: [],
  ...overrides,
});

describe("tables without a policy that are still granted (BS115)", () => {
  const granted = snapshot((tables) => {
    table(tables, "tags").policies = [];
    table(tables, "tags").grants = [
      { role: "authenticated", privileges: ["SELECT"] },
      { role: "service_role", privileges: ["SELECT"] },
    ];
  });

  it("reports RLS tables with API grants and no permissive policy", async () => {
    expect(await run(context(granted), "BS115")).toMatchObject([
      {
        severity: "warning",
        target: "public.tags",
        message: expect.stringContaining(
          "revoke all on table public.tags from public, anon, authenticated;",
        ),
      },
    ]);
  });

  it("skips exposed, excluded, service-only and policy-covered tables", async () => {
    const withConfig = (config: Parameters<typeof resolveConfig>[0]) => ({
      ...context(granted),
      config: resolveConfig(config, "/project"),
    });

    for (const config of [
      { database: { expose: { tags: ["select" as const] } } },
      { gen: { tables: { tags: { exclude: true } } } },
      { gen: { tables: { tags: { serviceRole: true } } } },
    ] satisfies Parameters<typeof resolveConfig>[0][]) {
      expect(await run(withConfig(config), "BS115")).toEqual([]);
    }

    const covered = snapshot((tables) => {
      table(tables, "tags").policies = [policy({ name: "tags_read" })];
      table(tables, "tags").grants = [
        { role: "authenticated", privileges: ["SELECT"] },
      ];
    });

    expect(await run(context(covered), "BS115")).toEqual([]);

    const ungranted = snapshot((tables) => {
      table(tables, "tags").policies = [];
      table(tables, "tags").grants = [
        { role: "service_role", privileges: ["SELECT"] },
      ];
    });

    expect(await run(context(ungranted), "BS115")).toEqual([]);
  });

  it("makes BS106 expect no grants for such tables under fromPolicies", async () => {
    const bare = snapshot((tables) => {
      table(tables, "tags").policies = [];
      table(tables, "tags").grants = [];
    });

    const config = (fromPolicies: boolean) => ({
      ...context(bare),
      config: resolveConfig(
        { blocks: { grants: { options: { fromPolicies } } } },
        "/project",
      ),
    });

    const targets = async (fromPolicies: boolean) =>
      (await run(config(fromPolicies), "BS106")).map(
        (finding) => finding.target,
      );

    expect(await targets(false)).toContain("public.tags:authenticated");
    expect(await targets(true)).not.toContain("public.tags:authenticated");

    const open = snapshot((tables) => {
      table(tables, "tags").policies = [];
      table(tables, "tags").grants = [];
      table(tables, "tags").rls = false;
    });

    const rlsOff = { ...context(open), config: config(true).config };

    expect(
      (await run(rlsOff, "BS106")).map((finding) => finding.target),
    ).toContain("public.tags:authenticated");
  });
});

describe("policy security rules", () => {
  it("pass the fixture schema", async () => {
    for (const code of [
      "BS109",
      "BS110",
      "BS111",
      "BS112",
      "BS113",
      "BS114",
      "BS115",
      "BS116",
      "BS215",
    ]) {
      expect(await run(context(base), code)).toEqual([]);
    }
  });

  it("flags auth.role() in policies and functions (BS109)", async () => {
    const snap = snapshot((tables) => {
      table(tables, "notes").policies = [
        policy({ using: "(auth.role() = 'authenticated'::text)" }),
      ];
    });

    snap.generator.functions.push({
      ...snap.generator.functions[0]!,
      schema: "public",
      name: "is_staff",
      definition: "select auth.role() = 'service_role'",
    });
    const findings = await run(context(snap), "BS109");
    expect(findings.map((finding) => finding.target)).toEqual([
      "public.notes.notes_extra",
      "public.is_staff",
    ]);
    expect(findings[0]!.message).toContain("to authenticated");
  });

  it("flags update policies without a select policy or with check (BS110)", async () => {
    const blind = snapshot((tables) => {
      table(tables, "notes").policies = [
        policy({ command: "update", check: "true" }),
      ];
    });

    expect(await run(context(blind), "BS110")).toMatchObject([
      {
        severity: "warning",
        message: expect.stringContaining("no select policy does"),
      },
    ]);

    const unchecked = snapshot((tables) => {
      table(tables, "notes").policies = [
        policy({ name: "notes_read" }),
        policy({ command: "update" }),
      ];
    });

    expect(await run(context(unchecked), "BS110")).toMatchObject([
      { severity: "info", message: expect.stringContaining("with check") },
    ]);
  });

  it("flags needless and unused API grants (BS111)", async () => {
    const snap = snapshot((tables) => {
      table(tables, "notes").grants = [
        { role: "authenticated", privileges: ["SELECT", "TRUNCATE"] },
        { role: "anon", privileges: ["SELECT"] },
      ];
    });

    expect(await run(context(snap), "BS111")).toMatchObject([
      {
        severity: "info",
        target: "public.notes:anon:unused",
        message: expect.stringContaining(
          "revoke select on table public.notes from anon;",
        ),
      },
      {
        severity: "warning",
        message: expect.stringContaining(
          "revoke truncate on table public.notes from authenticated;",
        ),
      },
    ]);
  });

  it("flags exposed security definer functions without a caller check (BS112)", async () => {
    const definer: ExtrasFunction = {
      schema: "public",
      name: "wipe",
      signature: "organization uuid",
      language: "sql",
      volatility: "volatile",
      securityDefiner: true,
      settings: { search_path: '""' },
      execute: ["anon", "authenticated"],
    };

    const withFunction = (body: string, fn = definer): Snapshot => ({
      ...base,
      generator: {
        ...base.generator,
        functions: [
          ...base.generator.functions,
          {
            ...base.generator.functions[0]!,
            schema: fn.schema,
            name: fn.name,
            definition: body,
          },
        ],
      },
      extras: { ...base.extras, functions: [fn] },
    });

    const open =
      "delete from public.notes where organization_id = organization";

    expect(await run(context(withFunction(open)), "BS112")).toMatchObject([
      {
        target: "public.wipe",
        message: expect.stringContaining(
          "revoke execute on function public.wipe(organization uuid) from anon, authenticated;",
        ),
      },
    ]);
    const checked = `${open} and (select auth.uid()) is not null`;
    expect(await run(context(withFunction(checked)), "BS112")).toEqual([]);
    const serviceOnly = `${open} and better_supabase.is_service_role()`;
    expect(await run(context(withFunction(serviceOnly)), "BS112")).toEqual([]);
    const revoked = withFunction(open, { ...definer, execute: [] });
    expect(await run(context(revoked), "BS112")).toEqual([]);
    const contract = `${open} and better_supabase.can('tenant', organization, 'notes.delete')`;
    expect(await run(context(withFunction(contract)), "BS112")).toEqual([]);

    const provided = `${open} and "authz".has('notes.delete')`;
    const plain = context(withFunction(provided));

    expect(await run(plain, "BS112")).toHaveLength(1);

    const withProvider = {
      ...plain,
      config: {
        ...plain.config,
        authorization: {
          requires: [
            { function: "authz.ids_organization", role: "authenticated" },
          ],
        },
      },
      // SAFETY: the rule reads only the provider's requires.
    } as unknown as DoctorContext;

    expect(await run(withProvider, "BS112")).toEqual([]);

    // A comment or a string that names auth.uid() is not a check.
    const commented = `${open}; -- the caller is checked by auth.uid() elsewhere\n/* auth.jwt() */`;
    expect(await run(context(withFunction(commented)), "BS112")).toHaveLength(
      1,
    );

    // An unqualified call to a function the provider lists is a check.
    const unqualified = `${open} and ids_organization('notes.delete') is not null`;

    const unqualifiedContext = {
      ...withProvider,
      snapshot: withFunction(unqualified),
    };

    expect(await run(unqualifiedContext, "BS112")).toEqual([]);

    // One level into an app function that checks the caller passes.
    const helper: ExtrasFunction = {
      ...definer,
      name: "guard",
      securityDefiner: false,
      execute: [],
    };

    const wrapped = withFunction(`${open}; perform public.guard();`);

    const withHelper: Snapshot = {
      ...wrapped,
      generator: {
        ...wrapped.generator,
        functions: [
          ...wrapped.generator.functions,
          {
            ...wrapped.generator.functions[0]!,
            schema: "public",
            name: "guard",
            definition: "select auth.uid()",
          },
        ],
      },
      extras: {
        ...wrapped.extras,
        functions: [...(wrapped.extras.functions ?? []), helper],
      },
    };

    expect(await run(context(withHelper), "BS112")).toEqual([]);
  });

  it("flags security definer functions open to the API roles that nothing exposes (BS116)", async () => {
    const definer: ExtrasFunction = {
      schema: "public",
      name: "wipe",
      signature: "organization uuid",
      language: "sql",
      volatility: "volatile",
      securityDefiner: true,
      settings: { search_path: '""' },
      execute: ["anon", "authenticated"],
    };

    const withFunctions = (
      functions: ExtrasFunction[],
      config: Parameters<typeof resolveConfig>[0] = {},
      snap: Snapshot = base,
    ): DoctorContext => ({
      ...context({ ...snap, extras: { ...snap.extras, functions } }),
      config: resolveConfig(config, "/project"),
    });

    expect(await run(withFunctions([definer]), "BS116")).toMatchObject([
      {
        severity: "warning",
        target: "public.wipe",
        message: expect.stringContaining(
          "revoke all on function public.wipe(organization uuid) from public, anon, authenticated;",
        ),
      },
    ]);
    expect(
      await run(
        withFunctions([definer], {
          database: {
            expose: { "wipe(uuid)": { execute: ["authenticated"] } },
          },
        }),
        "BS116",
      ),
    ).toEqual([]);
    expect(
      await run(withFunctions([{ ...definer, execute: [] }]), "BS116"),
    ).toEqual([]);
    expect(
      await run(
        withFunctions([{ ...definer, securityDefiner: false }]),
        "BS116",
      ),
    ).toEqual([]);

    const called = snapshot((tables) => {
      table(tables, "notes").policies = [
        policy({ using: "public.wipe(id)", functions: ["public.wipe"] }),
      ];
    });

    expect(await run(withFunctions([definer], {}, called), "BS116")).toEqual(
      [],
    );

    // A trigger function counts as a use.
    const triggered = snapshot((tables) => {
      table(tables, "notes").triggers = [
        {
          name: "wipe_it",
          timing: "before",
          events: ["insert"],
          level: "row",
          function: "public.wipe",
        },
      ];
    });

    expect(await run(withFunctions([definer], {}, triggered), "BS116")).toEqual(
      [],
    );

    // So does a function the provider's templates name.
    const plain = withFunctions([definer]);

    const provided = {
      ...plain,
      config: {
        ...plain.config,
        authorization: { functions: { idsWith: "public.{scope}_ids()" } },
      },
      // SAFETY: the rule reads only the provider's function templates.
    } as unknown as DoctorContext;

    expect(await run(provided, "BS116")).toHaveLength(1);

    const named = {
      ...provided,
      config: {
        ...provided.config,
        authorization: { functions: { idsWith: "public.w{scope}()" } },
      },
    } as unknown as DoctorContext;

    expect(await run(named, "BS116")).toEqual([]);

    const unqualified = {
      ...provided,
      config: {
        ...provided.config,
        authorization: { functions: { idsWith: "wipe", isPlatform: 1 } },
      },
    } as unknown as DoctorContext;

    expect(await run(unqualified, "BS116")).toHaveLength(1);
  });

  it("reads public and role-less update policies as anon and authenticated (BS110)", async () => {
    for (const roles of [["public"], []]) {
      const open = snapshot((tables) => {
        table(tables, "notes").policies = [
          policy({ command: "update", roles, check: "true" }),
          policy({
            name: "notes_strict",
            command: "update",
            permissive: false,
          }),
        ];
      });

      expect(await run(context(open), "BS110")).toMatchObject([
        {
          message: expect.stringContaining(
            "allows update for anon, authenticated",
          ),
        },
      ]);
    }

    const checked = snapshot((tables) => {
      table(tables, "notes").policies = [
        policy({ name: "notes_read" }),
        policy({ command: "update", check: "true" }),
      ];
    });

    expect(await run(context(checked), "BS110")).toEqual([]);
  });

  it("keeps the first storage policy of a name and reads one without for as all (BS113)", async () => {
    const text = [
      `create policy "logos write" on storage.objects for insert to authenticated with check (bucket_id = 'logos');`,
      `create policy "logos write" on storage.objects for select using (true);`,
    ].join("\n");

    expect(
      await run(
        context(base, {
          sqlFiles: [{ path: "supabase/schemas/storage.sql", text }],
        }),
        "BS113",
      ),
    ).toMatchObject([
      { message: expect.stringContaining("no select or update policy") },
    ]);

    const all = `${text}\ncreate policy logos_all on storage.objects to authenticated using (true);`;

    expect(
      await run(
        context(base, {
          sqlFiles: [{ path: "supabase/schemas/storage.sql", text: all }],
        }),
        "BS113",
      ),
    ).toEqual([]);
  });

  it("flags storage inserts without the upsert policies (BS113)", async () => {
    const file = (text: string) => ({
      sqlFiles: [{ path: "supabase/schemas/storage.sql", text }],
    });

    const insert =
      "create policy logos_insert on storage.objects for insert to authenticated with check (bucket_id = 'logos');";

    expect(await run(context(base, file(insert)), "BS113")).toMatchObject([
      { message: expect.stringContaining("no select or update policy") },
    ]);
    const trio = `${insert}\ncreate policy logos_read on storage.objects for select to authenticated using (bucket_id = 'logos');\ncreate policy logos_update on storage.objects for update to authenticated using (bucket_id = 'logos');`;
    expect(await run(context(base, file(trio)), "BS113")).toEqual([]);
  });

  it("flags policy helpers that read user_metadata (BS114)", async () => {
    const snap = snapshot((tables) => {
      table(tables, "notes").policies = [
        policy({
          using: "private.is_admin()",
          functions: ["private.is_admin"],
        }),
      ];
    });

    const sqlFiles = [
      {
        path: "supabase/schemas/private.sql",
        text: "create function private.is_admin() returns boolean language sql as $$ select (auth.jwt() -> 'user_metadata' ->> 'admin')::boolean $$;",
      },
    ];

    expect(await run(context(snap, { sqlFiles }), "BS114")).toMatchObject([
      { severity: "error", target: "private.is_admin" },
    ]);
  });

  it("flags zero-argument helpers called without select (BS215)", async () => {
    const bare = snapshot((tables) => {
      table(tables, "notes").policies = [
        policy({
          using: "(organization_id = better_supabase.current_tenant_id())",
          functions: ["better_supabase.current_tenant_id"],
        }),
      ];
    });

    expect(await run(context(bare), "BS215")).toMatchObject([
      {
        message: expect.stringContaining(
          "(select better_supabase.current_tenant_id())",
        ),
      },
    ]);

    const wrapped = snapshot((tables) => {
      table(tables, "notes").policies = [
        policy({
          using:
            "(organization_id = ( SELECT better_supabase.current_tenant_id() AS current_tenant_id))",
          functions: ["better_supabase.current_tenant_id"],
        }),
      ];
    });

    expect(await run(context(wrapped), "BS215")).toEqual([]);
  });
});

describe("policies without a role (BS117)", () => {
  it("passes the fixture schema", async () => {
    expect(await run(context(base), "BS117")).toEqual([]);
  });

  it("flags permissive policies for public and skips restrictive ones", async () => {
    const snap = snapshot((tables) => {
      table(tables, "notes").grants = [
        ...table(tables, "notes").grants,
        { role: "anon", privileges: ["SELECT"] },
      ];
      table(tables, "notes").policies = [
        ...table(tables, "notes").policies,
        policy({ name: "notes_no_role", roles: ["public"] }),
        policy({ name: "notes_no_roles", roles: [] }),
        policy({
          name: "notes_deny_archived",
          roles: ["public"],
          permissive: false,
          using: "(archived_at IS NULL)",
        }),
        policy({ name: "notes_named", roles: ["anon", "authenticated"] }),
      ];
    });

    const findings = await run(context(snap), "BS117");

    expect(findings).toMatchObject([
      {
        severity: "warning",
        target: "public.notes.notes_no_role",
        object: { kind: "policy", schema: "public", name: "notes_no_role" },
        message: expect.stringContaining("applies to public"),
      },
      { target: "public.notes.notes_no_roles" },
    ]);
  });

  it("reports info when anon holds no privilege on the table", async () => {
    const snap = snapshot((tables) => {
      const notes = table(tables, "notes");
      notes.policies = [policy({ name: "notes_no_role", roles: ["public"] })];
      notes.grants = notes.grants.filter((grant) => grant.role !== "anon");
      notes.columnGrants = [];
    });

    expect(await run(context(snap), "BS117")).toMatchObject([
      { severity: "info", target: "public.notes.notes_no_role" },
    ]);
  });
});

describe("partner checks on a tenant table (BS119)", () => {
  it("flags partner_tenant_ids and partner_can outside the partner tables", async () => {
    const snap = snapshot((tables) => {
      table(tables, "notes").policies = [
        policy({
          name: "notes_partner",
          using:
            "id in (select better_supabase.partner_tenant_ids('partner.organization.read'))",
        }),
      ];
      table(tables, "tags").policies = [
        policy({
          name: "tags_partner",
          using:
            "better_supabase.partner_can(partner_id, 'partner.organization.read')",
        }),
      ];
    });

    const findings = await run(context(snap), "BS119");

    expect(
      findings
        .map((finding) => finding.target)
        .toSorted((left, right) => left!.localeCompare(right!)),
    ).toEqual(["public.notes.notes_partner", "public.tags.tags_partner"]);
  });

  it("allows the same calls on the partner tables", async () => {
    const snap = snapshot((tables) => {
      const notes = table(tables, "notes");
      notes.name = "partners";
      notes.policies = [
        policy({
          using: "better_supabase.partner_can(id, 'partner.organization.read')",
        }),
      ];
    });

    expect(await run(context(snap), "BS119")).toEqual([]);
  });
});

describe("hand-written policy checks (BS120 to BS124, BS246, BS247)", () => {
  const files = (text: string, path = "supabase/schemas/policies.sql") => ({
    sqlFiles: [{ path, text }],
  });

  it("reports clauses a command doesn't take (BS120)", async () => {
    const failing = files(`create policy notes_add on public.notes
  for insert to authenticated
  using (true);
create policy notes_read on public.notes for select to authenticated
  with check (owner_id = (select auth.uid()));`);

    expect(
      (await run(context(base, failing), "BS120")).map((f) => f.location),
    ).toEqual([
      { file: "supabase/schemas/policies.sql", line: 1 },
      { file: "supabase/schemas/policies.sql", line: 4 },
    ]);

    const passing = files(`create policy notes_add on public.notes
  for insert to authenticated
  with check (exists (select 1 from public.tags t join public.notes n using (id)));
create policy notes_read on public.notes for select to authenticated
  using (owner_id = (select auth.uid()));`);

    expect(await run(context(base, passing), "BS120")).toEqual([]);
  });

  it("reports a permissive policy without a condition (BS121)", async () => {
    const failing = snapshot((tables) => {
      table(tables, "notes").policies = [
        policy({ name: "notes_read", using: null }),
        policy({ name: "notes_add", command: "insert", using: null }),
      ];
    });

    expect((await run(context(failing), "BS121")).map((f) => f.target)).toEqual(
      ["public.notes.notes_read", "public.notes.notes_add"],
    );

    const passing = snapshot((tables) => {
      table(tables, "notes").policies = [
        policy({ name: "notes_read" }),
        policy({
          name: "notes_add",
          command: "insert",
          using: null,
          check: "true",
        }),
        policy({ name: "notes_only", permissive: false, using: null }),
      ];
    });

    expect(await run(context(passing), "BS121")).toEqual([]);
  });

  it("reports a policy name created twice on one table (BS122)", async () => {
    const failing =
      files(`create policy "notes read" on notes for select using (true);
create policy "notes read" on public.notes for select using (false);`);

    expect(await run(context(base, failing), "BS122")).toMatchObject([
      {
        target: "public.notes.notes read",
        location: { file: "supabase/schemas/policies.sql", line: 2 },
      },
    ]);

    const passing =
      files(`create policy "notes read" on notes for select using (true);
drop policy if exists "notes read" on public.notes;
create policy "notes read" on public.notes for select using (false);
create policy "notes read" on public.tags for select using (false);`);

    expect(await run(context(base, passing), "BS122")).toEqual([]);
  });

  it("reports a policy that reads its own table (BS123)", async () => {
    const direct = snapshot((tables) => {
      table(tables, "notes").policies = [
        policy({
          using:
            "(EXISTS ( SELECT 1 FROM notes n WHERE (n.owner_id = auth.uid())))",
        }),
      ];
    });

    expect((await run(context(direct), "BS123")).map((f) => f.target)).toEqual([
      "public.notes.notes_extra",
    ]);

    const helper = (securityDefiner: boolean) => {
      const snap = snapshot((tables) => {
        table(tables, "notes").policies = [
          policy({
            using: "app_note_ids()",
            functions: ["public.app_note_ids"],
          }),
        ];
      });

      return {
        ...snap,
        extras: {
          ...snap.extras,
          functions: [
            ...(snap.extras.functions ?? []),
            {
              schema: "public",
              name: "app_note_ids",
              signature: "",
              language: "sql",
              volatility: "stable",
              securityDefiner,
              settings: {},
            } satisfies ExtrasFunction,
          ],
        },
      } satisfies Snapshot;
    };

    const body = files(
      "create function public.app_note_ids() returns setof uuid language sql stable as $$ select id from public.notes $$;",
    );

    expect(
      (await run(context(helper(false), body), "BS123")).map((f) => f.target),
    ).toEqual(["public.notes.notes_extra"]);
    expect(await run(context(helper(true), body), "BS123")).toEqual([]);

    const other = snapshot((tables) => {
      table(tables, "notes").policies = [
        policy({
          using: "(EXISTS ( SELECT 1 FROM tags t WHERE (t.id = notes.tag_id)))",
        }),
      ];
    });

    expect(await run(context(other), "BS123")).toEqual([]);
  });

  it("reports storage.foldername in a storage policy (BS124)", async () => {
    const failing =
      files(`create policy avatars_read on storage.objects for select to authenticated
  using ((storage.foldername(name))[1] = (select auth.uid())::text and bucket_id = 'avatars');`);

    expect(await run(context(base, failing), "BS124")).toMatchObject([
      { target: "storage.objects.avatars_read" },
    ]);

    const passing =
      files(`create policy avatars_read on storage.objects for select to authenticated
  using (bucket_id = 'avatars' and split_part(name, '/', 1) = (select auth.uid())::text);`);

    expect(await run(context(base, passing), "BS124")).toEqual([]);
  });

  it("pairs the set test form with an index (BS246, BS247)", async () => {
    const IN_FORM =
      "(organization_id IN ( SELECT better_supabase.tenant_ids_with('notes.read'::text) AS tenant_ids_with))";

    const ARRAY_FORM =
      "(organization_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('notes.read'::text) AS tenant_ids_with)))";

    const withUsing = (using: string, indexed = true) =>
      context(
        snapshot((tables) => {
          const notes = table(tables, "notes");

          notes.policies = [policy({ using })];

          if (!indexed) {
            notes.indexes = notes.indexes.filter(
              (index) => index.columns[0] !== "organization_id",
            );
          }
        }),
      );

    expect(await run(withUsing(IN_FORM), "BS246")).toMatchObject([
      {
        severity: "warning",
        target: "public.notes.notes_extra.organization_id",
        message: expect.stringContaining(
          "organization_id = any(array(select better_supabase.tenant_ids_with('notes.read'::text)))",
        ),
      },
    ]);
    expect(await run(withUsing(ARRAY_FORM), "BS246")).toEqual([]);
    // Without an index the hashed form is the faster one.
    expect(await run(withUsing(IN_FORM, false), "BS246")).toEqual([]);

    expect(await run(withUsing(ARRAY_FORM, false), "BS247")).toMatchObject([
      {
        severity: "warning",
        target: "public.notes.notes_extra.organization_id",
        message: expect.stringContaining("no index leads with organization_id"),
      },
    ]);
    expect(await run(withUsing(ARRAY_FORM), "BS247")).toEqual([]);
    expect(await run(withUsing(IN_FORM, false), "BS247")).toEqual([]);
  });

  describe("a negated set test (BS246)", () => {
    const CALL =
      "SELECT better_supabase.tenant_ids_with('notes.read'::text) AS tenant_ids_with";

    const withUsing = (using: string) =>
      context(
        snapshot((tables) => {
          table(tables, "notes").policies = [policy({ using })];
        }),
      );

    it.each([
      // Postgres stores `col not in (select ...)` in this form.
      `(NOT (organization_id IN ( ${CALL})))`,
      `NOT (organization_id IN (${CALL}))`,
      `(organization_id <> ALL (ARRAY( ${CALL})))`,
      `(NOT ((owner_id = auth.uid()) AND (organization_id IN ( ${CALL}))))`,
      `(NOT organization_id IN ( ${CALL}))`,
    ])("is not reported: %s", async (using) => {
      expect(await run(withUsing(using), "BS246")).toEqual([]);
    });

    it.each([
      `(organization_id IN ( ${CALL}))`,
      `((deleted_at IS NOT NULL) OR (organization_id IN ( ${CALL})))`,
      `((NOT archived) AND (organization_id IN ( ${CALL})))`,
      `((NOT (archived)) OR (organization_id IN ( ${CALL})))`,
      `(NOT (archived) AND (organization_id IN ( ${CALL})))`,
    ])("still reports the positive form: %s", async (using) => {
      expect(await run(withUsing(using), "BS246")).toMatchObject([
        {
          target: "public.notes.notes_extra.organization_id",
          message: expect.stringContaining("organization_id = any(array("),
        },
      ]);
    });
  });

  it("reports user_metadata in the policy text unless splinter does (BS114)", async () => {
    const snap = snapshot((tables) => {
      table(tables, "notes").policies = [
        policy({
          using:
            "(((auth.jwt() -> 'user_metadata'::text) ->> 'role'::text) = 'admin'::text)",
        }),
      ];
    });

    expect((await run(context(snap), "BS114")).map((f) => f.target)).toEqual([
      "public.notes.notes_extra",
    ]);

    const advisors = { describe: "test", lints: () => Promise.resolve([]) };

    expect(
      await runRules(
        context(snap, { advisors }),
        RULES.filter((rule) => ["BS100", "BS114"].includes(rule.code)),
      ),
    ).toEqual([]);

    const clean = snapshot((tables) => {
      table(tables, "notes").policies = [policy({})];
    });

    expect(await run(context(clean), "BS114")).toEqual([]);
  });
});
