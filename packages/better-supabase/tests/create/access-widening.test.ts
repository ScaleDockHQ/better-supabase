import { describe, expect, it } from "vitest";

import type {
  PlanDeltaLike,
  PlanIdLike,
} from "../../src/create/access-widening.ts";

import { accessWidening } from "../../src/create/access-widening.ts";

type Id = PlanIdLike & Record<string, unknown>;

const table = (name = "todos"): Id => ({
  kind: "table",
  schema: "public",
  name,
});

const view = (name = "todo_list"): Id => ({
  kind: "view",
  schema: "public",
  name,
});

const fn = (args: string[] = ["uuid"]): Id => ({
  kind: "function",
  schema: "public",
  name: "archive",
  args,
});

const policy = (name = "read"): Id => ({
  kind: "policy",
  schema: "public",
  table: "todos",
  name,
});

const acl = (target: Id, grantee: string, column?: string): Id => ({
  kind: "acl",
  target,
  grantee,
  ...(column === undefined ? {} : { column }),
});

const defaults = (grantee: string, objtype = "r", schema?: string): Id => ({
  kind: "defaultPrivilege",
  role: "postgres",
  schema: schema ?? null,
  objtype,
  grantee,
});

const add = (id: Id, payload: Record<string, unknown> = {}): PlanDeltaLike => ({
  verb: "add",
  fact: { id, payload },
});

const remove = (
  id: Id,
  payload: Record<string, unknown> = {},
): PlanDeltaLike => ({ verb: "remove", fact: { id, payload } });

const set = (
  id: Id,
  attr: string,
  from: unknown,
  to: unknown,
): PlanDeltaLike => ({ verb: "set", id, attr, from, to });

const grant = (id: Id, ...privileges: string[]): PlanDeltaLike =>
  add(id, { privileges });

const def = (attributes: string, body = "select 1"): string =>
  `CREATE OR REPLACE FUNCTION public.archive(id uuid)\n RETURNS void\n LANGUAGE sql\n${attributes}AS $function$${body}$function$\n`;

const messages = (
  deltas: PlanDeltaLike[],
  restrictive: string[] = [],
): string[] =>
  accessWidening(deltas, { restrictive: new Set(restrictive) }).map(
    ({ kind, message }) => `${kind}: ${message}`,
  );

describe("accessWidening", () => {
  it.each<[string, PlanDeltaLike, string]>([
    [
      "row level security turned off",
      set(table(), "rowSecurity", true, false),
      "row_security: row level security is turned off on public.todos",
    ],
    [
      "force row level security dropped",
      set(table(), "forceRowSecurity", true, false),
      "row_security: row level security is no longer forced on the owner of public.todos",
    ],
    [
      "a dropped policy",
      remove(policy(), { permissive: true }),
      "policy: policy public.todos.read is dropped",
    ],
    [
      "a new permissive policy",
      add(policy(), { permissive: true, roles: ["anon", "authenticated"] }),
      "policy: permissive policy public.todos.read lets anon, authenticated through",
    ],
    [
      "a rewritten USING",
      set(policy(), "usingExpr", "false", "true"),
      "policy: policy public.todos.read changes its USING expression",
    ],
    [
      "a rewritten WITH CHECK",
      set(policy(), "checkExpr", "false", null),
      "policy: policy public.todos.read changes its WITH CHECK expression",
    ],
    [
      "a role added to a policy",
      set(policy(), "roles", ["authenticated"], ["anon", "authenticated"]),
      "policy: policy public.todos.read lets anon through",
    ],
    [
      "a policy for another command",
      set(policy(), "cmd", "r", "*"),
      "policy: policy public.todos.read covers other commands",
    ],
    [
      "a restrictive policy turned permissive",
      set(policy(), "permissive", false, true),
      "policy: policy public.todos.read turns from restrictive to permissive",
    ],
    [
      "a table grant to anon",
      grant(acl(table(), "anon"), "SELECT", "INSERT"),
      "grant: anon gets SELECT, INSERT on public.todos",
    ],
    [
      "a wider table grant",
      set(
        acl(table(), "authenticated"),
        "privileges",
        ["SELECT"],
        ["SELECT", "DELETE"],
      ),
      "grant: authenticated gets DELETE on public.todos",
    ],
    [
      "a column grant",
      grant(acl(table(), "anon", "email"), "SELECT"),
      "grant: anon gets SELECT (email) on public.todos",
    ],
    [
      "a schema grant to PUBLIC",
      grant(acl({ kind: "schema", name: "private" }, "PUBLIC"), "USAGE"),
      "grant: PUBLIC gets USAGE on private",
    ],
    [
      "a function grant",
      grant(acl(fn(), "anon"), "EXECUTE"),
      "grant: anon gets EXECUTE on public.archive(uuid)",
    ],
    [
      "the default execute of PUBLIC given back",
      remove(acl(fn(), "PUBLIC"), { privileges: [] }),
      "grant: PUBLIC gets EXECUTE on public.archive(uuid)",
    ],
    [
      "a view that stops being security_invoker",
      set(view(), "reloptions", ["security_invoker=true"], null),
      "view: public.todo_list is no longer security_invoker, so it reads past row level security",
    ],
    [
      "a function that becomes security definer",
      set(fn(), "def", def(""), def(" SECURITY DEFINER\n")),
      "function: public.archive(uuid) becomes security definer",
    ],
    [
      "default privileges",
      grant(defaults("anon", "r", "public"), "SELECT"),
      "default_privileges: anon gets SELECT on the tables postgres creates in public from now on",
    ],
    [
      "wider default privileges",
      set(defaults("anon"), "privileges", [], ["SELECT"]),
      "default_privileges: anon gets SELECT on the tables postgres creates from now on",
    ],
    [
      "default execute of PUBLIC given back",
      remove(defaults("PUBLIC", "f"), { privileges: [] }),
      "default_privileges: PUBLIC gets EXECUTE on the functions postgres creates from now on",
    ],
    [
      "a role that gets BYPASSRLS",
      set({ kind: "role", name: "app" }, "bypassRls", false, true),
      "role: role app gets BYPASSRLS",
    ],
    [
      "a role that becomes superuser",
      set({ kind: "role", name: "app" }, "superuser", false, true),
      "role: role app gets SUPERUSER",
    ],
    [
      "an API role that joins another role",
      add({ kind: "membership", member: "authenticated", role: "admin" }),
      "role: authenticated becomes a member of admin",
    ],
  ])("finds %s", (_, delta, expected) => {
    expect(messages([delta])).toEqual([expected]);
  });

  it.each<[string, PlanDeltaLike[]]>([
    ["RLS turned on", [set(table(), "rowSecurity", false, true)]],
    ["another table attribute", [set(table(), "persistence", true, false)]],
    [
      "a new restrictive policy",
      [add(policy(), { permissive: false, roles: ["PUBLIC"] })],
    ],
    [
      "a policy that loses a role",
      [set(policy(), "roles", ["anon", "authenticated"], ["authenticated"])],
    ],
    ["a policy narrowed to one command", [set(policy(), "cmd", "*", "r")]],
    ["a policy turned restrictive", [set(policy(), "permissive", true, false)]],
    ["a renamed policy", [set(policy(), "comment", null, "x")]],
    [
      "a grant to service_role",
      [grant(acl(table(), "service_role"), "SELECT")],
    ],
    ["a grant without rows", [grant(acl(table(), "anon"), "REFERENCES")]],
    [
      "a sequence grant",
      [
        grant(
          acl({ kind: "sequence", schema: "public", name: "s" }, "anon"),
          "USAGE",
        ),
      ],
    ],
    [
      "an acl without a target",
      [grant({ kind: "acl", grantee: "anon" }, "SELECT")],
    ],
    [
      "a revoke",
      [
        set(
          acl(table(), "anon"),
          "privileges",
          ["SELECT", "INSERT"],
          ["SELECT"],
        ),
        remove(acl(table("notes"), "anon"), { privileges: ["SELECT"] }),
      ],
    ],
    [
      "a table grant narrowed to columns",
      [
        remove(acl(table(), "anon"), { privileges: ["SELECT"] }),
        grant(acl(table(), "anon", "title"), "SELECT"),
      ],
    ],
    [
      "a table grant narrowed to columns next to other privileges",
      [
        set(
          acl(table(), "anon"),
          "privileges",
          ["INSERT", "SELECT"],
          ["INSERT"],
        ),
        grant(acl(table(), "anon", "title"), "SELECT"),
      ],
    ],
    [
      "a view with other options",
      [set(view(), "reloptions", null, ["security_barrier=true"])],
    ],
    [
      "a function's new body that mentions security definer",
      [
        set(
          fn(),
          "def",
          def(""),
          def("", "\n LANGUAGE x\n SECURITY DEFINER\n"),
        ),
      ],
    ],
    [
      "a function that already was security definer",
      [
        set(
          fn(),
          "def",
          def(" SECURITY DEFINER\n"),
          def(" SECURITY DEFINER\n", "select 2"),
        ),
      ],
    ],
    ["a function without a definition", [set(fn(), "def", null, null)]],
    ["default privileges on types", [grant(defaults("anon", "T"), "USAGE")]],
    [
      "default privileges taken away",
      [remove(defaults("anon"), { privileges: ["SELECT"] })],
    ],
    [
      "a role that loses BYPASSRLS",
      [set({ kind: "role", name: "app" }, "bypassRls", true, false)],
    ],
    [
      "an app role that joins another role",
      [add({ kind: "membership", member: "app", role: "admin" })],
    ],
    [
      "an object of another kind",
      [
        add({ kind: "index", schema: "public", name: "i" }),
        remove({ kind: "index", schema: "public", name: "i" }),
        set({ kind: "index", schema: "public", name: "i" }, "def", "a", "b"),
        { verb: "link", edge: {} },
        { verb: "unlink", edge: {} },
      ],
    ],
  ])("does not count %s", (_, deltas) => {
    expect(messages(deltas)).toEqual([]);
  });

  it("does not count a table the plan creates or drops, with its policies and grants", () => {
    expect(
      messages([
        add(table()),
        add(policy(), { permissive: true, roles: ["PUBLIC"] }),
        grant(acl(table(), "authenticated"), "SELECT"),
      ]),
    ).toEqual([]);

    expect(
      messages([remove(table()), remove(policy(), { permissive: true })]),
    ).toEqual([]);

    expect(
      messages([remove(fn()), remove(acl(fn(), "PUBLIC"), { privileges: [] })]),
    ).toEqual([]);
  });

  it("counts a new view that reads past RLS once an API role can select from it", () => {
    const granted = grant(acl(view(), "anon"), "SELECT", "INSERT");

    const materialized: Id = {
      kind: "materializedView",
      schema: "public",
      name: "totals",
    };

    expect(messages([add(view()), granted])).toEqual([
      "view: public.todo_list is new, reads past row level security and anon can select from it",
    ]);
    expect(
      messages([
        add(materialized),
        grant(acl(materialized, "authenticated"), "SELECT"),
      ]),
    ).toEqual([
      "view: public.totals is new, reads past row level security and authenticated can select from it",
    ]);
    expect(messages([add(view())])).toEqual([]);
    expect(
      messages([add(view(), { reloptions: ["security_invoker=on"] }), granted]),
    ).toEqual([]);
    expect(
      messages([add(view()), grant(acl(view(), "anon"), "INSERT")]),
    ).toEqual([]);
  });

  it("turns the meaning around for a restrictive policy of the target", () => {
    const name = "public.todos.read";

    const judge = (delta: PlanDeltaLike): string[] => messages([delta], [name]);

    expect(
      judge(set(policy(), "roles", ["PUBLIC"], ["authenticated"])),
    ).toEqual([`policy: restrictive policy ${name} no longer holds PUBLIC`]);
    expect(
      judge(set(policy(), "roles", ["anon"], ["anon", "authenticated"])),
    ).toEqual([]);
    expect(judge(set(policy(), "cmd", "*", "r"))).toEqual([
      `policy: policy ${name} covers other commands`,
    ]);
    expect(judge(set(policy(), "cmd", "r", "*"))).toEqual([]);
  });

  it("reports the same change once", () => {
    const again = remove(policy(), { permissive: true });

    expect(messages([again, again])).toHaveLength(1);
  });
});
