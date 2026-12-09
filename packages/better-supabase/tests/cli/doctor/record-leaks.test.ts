import { describe, expect, it } from "vitest";

import type { DoctorContext } from "../../../src/cli/doctor/rules.ts";
import type { InventoryFunction } from "../../../src/config/snapshot.ts";

import { recordLeaks } from "../../../src/cli/doctor/record-leaks.ts";
import { RULES } from "../../../src/cli/doctor/rules.ts";

const rule = RULES.find((candidate) => candidate.code === "BS125")!;

async function findings(
  files: Record<string, string>,
  functionInventory?: readonly InventoryFunction[],
) {
  const context = {
    snapshot: { extras: functionInventory ? { functionInventory } : {} },
    sqlFiles: Object.entries(files).map(([path, text]) => ({ path, text })),
  };

  // SAFETY: BS125 reads only `sqlFiles` and the snapshot's function inventory.
  return rule.check(context as unknown as DoctorContext);
}

/** A function that loads a note by id, then checks the caller's access. */
const leaky = (
  name: string,
  missing = "raise exception 'note not found' using errcode = 'P0002', hint = 'NOTE_NOT_FOUND';",
): string => `create or replace function public.${name}(note uuid, body text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_org uuid;
begin
  select n.organization_id into v_org from public.notes n where n.id = ${name}.note;
  if v_org is null then
    ${missing}
  end if;
  if not public.has_permission(v_org, 'notes.write') then
    raise exception 'not allowed' using errcode = '42501', hint = 'NOTE_FORBIDDEN';
  end if;
  update public.notes set body = ${name}.body where id = ${name}.note;
end $$;
grant execute on function public.${name}(uuid, text) to authenticated;
`;

describe("BS125 records of another organization", () => {
  it("reports a not-found raise before a 42501 raise, with what each caller gets", async () => {
    const [finding, ...rest] = await findings({
      "supabase/schemas/notes.sql": `create table public.notes (id uuid);\n${leaky("edit_note")}`,
    });

    expect(rest).toEqual([]);
    expect(finding).toMatchObject({
      target: "public.edit_note(uuid, text)",
      location: { file: "supabase/schemas/notes.sql", line: 2 },
      object: { kind: "function", schema: "public", name: "edit_note" },
    });
    expect(finding!.message).toContain("P0002 NOTE_NOT_FOUND");
    expect(finding!.message).toContain("42501 NOTE_FORBIDDEN");
  });

  it("reports a quiet return for a missing id, and attributes after the body", () => {
    // Function replacers: a string replacement reads `$$` as one `$`.
    const sql = leaky("archive_note", "return;")
      .replace(
        "returns void\nlanguage plpgsql\nsecurity definer\nset search_path = ''\nas $$",
        () => "returns void as $$",
      )
      .replace("end $$;", () => "end $$ language plpgsql security definer;");

    expect(recordLeaks(sql)).toMatchObject([
      {
        name: "archive_note",
        kind: "return-then-forbidden",
        missing: "return",
      },
    ]);
  });

  it("skips a function whose guard checks an organization the caller passes", () => {
    const sql = `create function public.move_note(org uuid, note uuid) returns void
language plpgsql security definer as $$
begin
  perform 1 from public.notes n where n.id = move_note.note and n.organization_id = move_note.org;
  if not found then
    raise exception 'note not found' using errcode = 'P0002', hint = 'NOTE_NOT_FOUND';
  end if;
  if not public.has_permission(move_note.org, 'notes.write') then
    raise exception 'not allowed' using errcode = '42501';
  end if;
end $$;`;

    expect(recordLeaks(sql)).toEqual([]);
  });

  it("skips SQL-language and security invoker functions, where RLS hides the row", () => {
    const invoker = leaky("edit_note").replace("security definer\n", "");

    const plainSql = `create function public.note_body(note uuid) returns text
language sql security definer as $$
  select body from public.notes where id = note and public.has_permission(organization_id, 'notes.read')
$$;`;

    expect(recordLeaks(`${invoker}\n${plainSql}`)).toEqual([]);
  });

  it("skips a function that settles the caller's access before its lookup", () => {
    const sql = leaky("edit_note").replace(
      "begin\n",
      "begin\n  if not public.is_staff() then\n    raise exception 'staff only' using errcode = '42501';\n  end if;\n",
    );

    expect(recordLeaks(sql)).toEqual([]);
  });

  it("skips a function that answers a caller without access as missing", () => {
    const sql = leaky("edit_note").replace(
      "  if not public.has_permission(v_org, 'notes.write') then",
      "  if not public.has_permission(v_org, 'notes.read') then\n    raise exception 'note not found' using errcode = 'P0002', hint = 'NOTE_NOT_FOUND';\n  end if;\n  if not public.has_permission(v_org, 'notes.write') then",
    );

    const combined = leaky("edit_note").replace(
      "if v_org is null then",
      "if v_org is null or not public.has_permission(v_org, 'notes.read') then",
    );

    expect(recordLeaks(sql)).toEqual([]);
    expect(recordLeaks(combined)).toEqual([]);
  });

  it("reports a caller without access who gets another not-found than a missing id", () => {
    const readTest = (hint: string, message: string): string =>
      leaky("edit_note").replace(
        "  if not public.has_permission(v_org, 'notes.write') then",
        `  if not public.has_permission(v_org, 'notes.read') then\n    raise exception '${message}' using errcode = 'P0002', hint = '${hint}';\n  end if;\n  if not public.has_permission(v_org, 'notes.write') then`,
      );

    const [hint, ...rest] = recordLeaks(
      readTest("NOTE_HIDDEN", "note not found"),
    );

    expect(rest).toEqual([]);
    expect(hint).toMatchObject({
      name: "edit_note",
      kind: "not-found-then-other-not-found",
      missing: 'P0002 NOTE_NOT_FOUND "note not found"',
      foreign: 'P0002 NOTE_HIDDEN "note not found"',
    });
    // The same hint with another message tells them apart as well.
    expect(
      recordLeaks(readTest("NOTE_NOT_FOUND", "no note you can edit")),
    ).toMatchObject([{ kind: "not-found-then-other-not-found" }]);
    // The same answer hides the record.
    expect(recordLeaks(readTest("NOTE_NOT_FOUND", "note not found"))).toEqual(
      [],
    );
  });

  it("skips another not-found only a reader reaches, with the missing answer for everyone else", () => {
    const nested = leaky("edit_note").replace(
      "  if not public.has_permission(v_org, 'notes.write') then\n    raise exception 'not allowed' using errcode = '42501', hint = 'NOTE_FORBIDDEN';\n  end if;",
      "  if not public.has_permission(v_org, 'notes.write') then\n    if public.has_permission(v_org, 'notes.read') then\n      raise exception 'note not shared with you' using errcode = 'P0002', hint = 'NOTE_NOT_SHARED';\n    end if;\n    raise exception 'note not found' using errcode = 'P0002', hint = 'NOTE_NOT_FOUND';\n  end if;",
    );

    // Everyone else gets another not-found than a missing id: still a leak.
    const other = nested.replace(
      "    raise exception 'note not found' using errcode = 'P0002', hint = 'NOTE_NOT_FOUND';\n  end if;\n  update",
      "    raise exception 'no note you can read' using errcode = 'P0002', hint = 'NOTE_NOT_FOUND';\n  end if;\n  update",
    );

    expect(nested).toContain("hint = 'NOTE_NOT_SHARED'");
    expect(other).toContain("'no note you can read'");
    expect(recordLeaks(nested)).toEqual([]);
    expect(recordLeaks(other)).toMatchObject([
      { kind: "not-found-then-other-not-found" },
    ]);
  });

  it("skips a refusal only a reader reaches, with the missing answer for everyone else", () => {
    const nested = leaky("edit_note").replace(
      "  if not public.has_permission(v_org, 'notes.write') then\n    raise exception 'not allowed' using errcode = '42501', hint = 'NOTE_FORBIDDEN';\n  end if;",
      "  if not public.has_permission(v_org, 'notes.write') then\n    if public.has_permission(v_org, 'notes.read') then\n      raise exception 'not allowed' using errcode = '42501', hint = 'NOTE_FORBIDDEN';\n    end if;\n    raise exception 'note not found' using errcode = 'P0002', hint = 'NOTE_NOT_FOUND';\n  end if;",
    );

    // The same shape that falls through to the write: still a leak.
    const through = leaky("edit_note").replace(
      "  if not public.has_permission(v_org, 'notes.write') then",
      "  if public.is_locked(v_org) then",
    );

    expect(nested).toContain(
      "if public.has_permission(v_org, 'notes.read') then",
    );

    // A fallback with another answer than the lookup's tells the two apart.
    const other = nested.replace(
      "raise exception 'note not found' using errcode = 'P0002', hint = 'NOTE_NOT_FOUND';\n  end if;\n  update",
      "raise exception 'no note you can read' using errcode = 'P0002', hint = 'NOTE_HIDDEN';\n  end if;\n  update",
    );

    expect(recordLeaks(nested)).toEqual([]);
    expect(recordLeaks(through)).toHaveLength(1);
    expect(other).toContain("NOTE_HIDDEN");
    expect(recordLeaks(other)).toMatchObject([
      { missing: "P0002 NOTE_NOT_FOUND", foreign: "P0002 NOTE_HIDDEN" },
    ]);
  });

  it("skips a lookup whose own where clause checks the caller's access", () => {
    const lookup =
      "select n.organization_id into v_org from public.notes n where n.id = edit_note.note;";

    const filtered = leaky("edit_note").replace(
      lookup,
      "select n.organization_id into v_org from public.notes n where n.id = edit_note.note and public.has_permission(n.organization_id, 'notes.read');",
    );

    // A check inside a subquery of the select list doesn't filter the row.
    const nested = leaky("edit_note").replace(
      lookup,
      "select n.organization_id, (select count(*) from public.tags t where public.has_permission(t.organization_id, 'tags.read')) into v_org from public.notes n where n.id = edit_note.note;",
    );

    expect(filtered).toContain("notes.read");
    expect(nested).toContain("tags.read");
    expect(recordLeaks(filtered)).toEqual([]);
    expect(recordLeaks(nested)).toHaveLength(1);
  });

  it("skips a lookup that keeps only the caller's own row", () => {
    const lookup =
      "select n.organization_id into v_org from public.notes n where n.id = edit_note.note;";

    const own = leaky("edit_note").replace(
      lookup,
      "select n.organization_id into v_org from public.notes n where n.id = edit_note.note and n.author_id = (select auth.uid());",
    );

    const flipped = leaky("edit_note").replace(
      lookup,
      "select n.organization_id into v_org from public.notes n where n.id = edit_note.note and auth.uid() = n.author_id;",
    );

    // An ownership test inside a subquery filters that table, not the note.
    const nested = leaky("edit_note").replace(
      lookup,
      "select n.organization_id into v_org from public.notes n where n.id = edit_note.note and n.id in (select t.note_id from public.tags t where t.owner_id = auth.uid());",
    );

    expect(own).toContain("n.author_id = (select auth.uid())");
    expect(flipped).toContain("auth.uid() = n.author_id");
    expect(nested).toContain("t.owner_id = auth.uid()");
    expect(recordLeaks(own)).toEqual([]);
    expect(recordLeaks(flipped)).toEqual([]);
    expect(recordLeaks(nested)).toHaveLength(1);
  });

  it("still reports a second record read by id after the caller's own row", () => {
    // The caller's own draft is filtered, but the note it targets is not.
    const second = leaky("edit_note")
      .replace(
        "  select n.organization_id into v_org from public.notes n where n.id = edit_note.note;",
        "  select d.id into v_draft from public.drafts d where d.id = edit_note.note and d.user_id = auth.uid();\n  if v_draft is null then\n    raise exception 'draft not found' using errcode = 'P0002', hint = 'DRAFT_NOT_FOUND';\n  end if;\n  select n.organization_id into v_org from public.notes n where n.id = edit_note.body::uuid;",
      )
      .replace("  v_org uuid;", "  v_org uuid;\n  v_draft uuid;");

    expect(second).toContain("d.user_id = auth.uid()");
    expect(recordLeaks(second)).toMatchObject([
      { missing: "P0002 NOTE_NOT_FOUND", foreign: "42501 NOTE_FORBIDDEN" },
    ]);
  });

  it("reports a check whose permission an action argument picks", () => {
    // The action picks the permission key; the check still runs in the
    // note's own organization, so a foreign note gets the 42501.
    const picked = leaky("edit_note").replace(
      "if not public.has_permission(v_org, 'notes.write') then",
      "if not public.has_permission(v_org, case when edit_note.body in ('draft', 'note') then 'notes.write' else 'notes.manage' end) then",
    );

    // An argument the check runs in is still an organization the caller names.
    const named = leaky("edit_note").replace(
      "if not public.has_permission(v_org, 'notes.write') then",
      "if not public.has_permission(edit_note.body::uuid, 'notes.write') then",
    );

    expect(picked).toContain("edit_note.body in ('draft', 'note')");
    expect(named).toContain("edit_note.body::uuid");
    expect(recordLeaks(picked)).toHaveLength(1);
    expect(recordLeaks(named)).toEqual([]);
  });

  it("reports a lookup after a check that only asks for a signed-in caller", () => {
    const signedIn = leaky("edit_note").replace(
      "  select n.organization_id into v_org",
      "  if auth.uid() is null then\n    raise exception 'sign in first' using errcode = '42501', hint = 'NOTE_FORBIDDEN';\n  end if;\n  select n.organization_id into v_org",
    );

    // A check on the caller's access before the lookup still settles it.
    const settled = leaky("edit_note").replace(
      "  select n.organization_id into v_org",
      "  if not public.is_staff() then\n    raise exception 'staff only' using errcode = '42501', hint = 'NOTE_FORBIDDEN';\n  end if;\n  select n.organization_id into v_org",
    );

    expect(signedIn).toContain("if auth.uid() is null then");
    expect(settled).toContain("if not public.is_staff() then");
    expect(recordLeaks(signedIn)).toHaveLength(1);
    expect(recordLeaks(settled)).toEqual([]);
  });

  it("skips a function authenticated may not run, from the SQL or the database", async () => {
    const revoked = leaky("edit_note").replace(
      "grant execute on function public.edit_note(uuid, text) to authenticated;",
      "revoke execute on function public.edit_note(uuid, text) from public, authenticated;",
    );

    expect(recordLeaks(revoked)).toEqual([]);
    expect(
      await findings({ "supabase/schemas/notes.sql": leaky("edit_note") }, [
        {
          schema: "public",
          name: "edit_note",
          signature: "note uuid, body text",
          execute: ["service_role"],
          policy: false,
          trigger: false,
        },
      ]),
    ).toEqual([]);
  });

  it("leaves block files to the repo's ratchet and reports a function once", async () => {
    expect(
      await findings({
        "supabase/schemas/_better_supabase/notes.sql": `-- @bsb-block notes@1 managed\n${leaky("edit_note")}`,
      }),
    ).toEqual([]);

    const twice = await findings({
      "supabase/schemas/notes.sql": leaky("edit_note"),
      "supabase/migrations/20270101000000_notes.sql": leaky("edit_note"),
    });

    expect(twice).toHaveLength(1);
  });

  it("skips a function a newer migration drops, and one a block file defines", async () => {
    expect(
      await findings({
        "supabase/migrations/20270102000000_drop.sql":
          "DROP FUNCTION public.edit_note(uuid, text);",
        "supabase/migrations/20270101000000_notes.sql": leaky("edit_note"),
      }),
    ).toEqual([]);
    expect(
      await findings({
        "supabase/schemas/_better_supabase/notes.sql": `-- @bsb-block notes@1 managed\n${leaky("edit_note")}`,
        "supabase/migrations/20270101000000_notes.sql": leaky("edit_note"),
      }),
    ).toEqual([]);
    expect(
      await findings({
        "supabase/migrations/20270102000000_again.sql": `drop function public.edit_note(uuid, text);\n${leaky("edit_note")}`,
      }),
    ).toHaveLength(1);
  });

  /** `leaky`, in a quoted schema, with an extra argument list after `note uuid`. */
  const overload = (extra: string): string =>
    leaky("edit_note")
      .replace(
        "public.edit_note(note uuid, body text)",
        `"api"."edit_note"(note uuid, body text${extra})`,
      )
      .replaceAll(
        "public.edit_note(uuid, text)",
        `"api"."edit_note"(uuid, text${extra.replaceAll(/, \w+ /g, ", ")})`,
      );

  it("reads a drop with quoted names and array or multi-word types", async () => {
    const created = overload(", tags text[], at TIMESTAMP with time zone");

    expect(
      await findings({
        "supabase/migrations/20270102000000_cleanup.sql":
          'DROP FUNCTION "api"."edit_note"(uuid, text, text[], timestamp WITH time zone);',
        "supabase/migrations/20270101000000_notes.sql": created,
      }),
    ).toEqual([]);
  });

  it("drops the old overload when a migration changes a signature", async () => {
    const guarded = overload(", tags text[]").replace(
      "if v_org is null then",
      "if v_org is null or not public.has_permission(v_org, 'notes.read') then",
    );

    // The old overload goes; the new one is judged on its own body.
    expect(
      await findings({
        "supabase/migrations/20270102000000_cleanup.sql": `DROP FUNCTION "api"."edit_note"(uuid, text);\n${guarded}`,
        "supabase/migrations/20270101000000_notes.sql": overload(""),
      }),
    ).toEqual([]);
    expect(
      await findings({
        "supabase/migrations/20270102000000_cleanup.sql": `DROP FUNCTION "api"."edit_note"(uuid, text);\n${overload(", tags text[]")}`,
        "supabase/migrations/20270101000000_notes.sql": overload(""),
      }),
    ).toMatchObject([
      {
        target: "api.edit_note(uuid, text, text[])",
        location: { file: "supabase/migrations/20270102000000_cleanup.sql" },
      },
    ]);
  });

  it("supersedes every earlier definition of a function a later migration drops", async () => {
    expect(
      await findings({
        "supabase/migrations/20270104000000_cleanup.sql":
          'DROP FUNCTION "api"."edit_note"(uuid, text);',
        "supabase/migrations/20270103000000_third.sql": overload(""),
        "supabase/migrations/20270102000000_second.sql": overload(""),
        "supabase/migrations/20270101000000_first.sql": overload(""),
      }),
    ).toEqual([]);
  });

  it("keeps a function live when a later migration drops another overload", async () => {
    expect(
      await findings({
        "supabase/migrations/20270102000000_cleanup.sql":
          'DROP FUNCTION "api"."edit_note"(uuid, text, text[]);',
        "supabase/migrations/20270101000000_notes.sql": overload(""),
      }),
    ).toMatchObject([
      {
        target: "api.edit_note(uuid, text)",
        location: { file: "supabase/migrations/20270101000000_notes.sql" },
      },
    ]);
  });

  it("reads the drops after a string that holds a quote", async () => {
    // Each body returns a literal with an apostrophe that a plain quote
    // scanner would read as the start of a string.
    for (const literal of [
      String.raw`E'it\'s'`,
      "$msg$it's$msg$",
      `'a' || "it's"`,
    ]) {
      const other = `CREATE OR REPLACE FUNCTION "api"."other"() RETURNS text LANGUAGE plpgsql AS $function$\nbegin\n  return ${literal};\nend\n$function$;`;

      expect(
        await findings({
          "supabase/migrations/20270102000000_cleanup.sql": `${other}\nDROP FUNCTION "api"."edit_note"(uuid, text);`,
          "supabase/migrations/20270101000000_notes.sql": overload(""),
        }),
      ).toEqual([]);
    }
  });

  it("reads a drop inside a do block", async () => {
    expect(
      await findings({
        "supabase/migrations/20270102000000_cleanup.sql":
          'do $$ begin drop function if exists "api"."edit_note"(uuid, text); exception when dependent_objects_still_exist then null; end $$;',
        "supabase/migrations/20270101000000_notes.sql": overload(""),
      }),
    ).toEqual([]);
  });

  it("judges the last of two definitions of an overload in one migration", async () => {
    const guarded = overload("").replace(
      "if v_org is null then",
      "if v_org is null or not public.has_permission(v_org, 'notes.read') then",
    );

    expect(
      await findings({
        "supabase/migrations/20270101000000_notes.sql": `${overload("")}\n${guarded}`,
      }),
    ).toEqual([]);
    expect(
      await findings({
        "supabase/migrations/20270101000000_notes.sql": `${guarded}\n${overload("")}`,
      }),
    ).toHaveLength(1);
  });

  it("reads the drops of a migration named like the library's", async () => {
    // A project diff whose name matches the library's module migrations still
    // drops the project's function.
    expect(
      await findings({
        "supabase/migrations/20270102000000_better_supabase_upgrade.sql":
          'DROP FUNCTION "api"."edit_note"(uuid, text);',
        "supabase/migrations/20270101000000_notes.sql": overload(""),
      }),
    ).toEqual([]);
    expect(
      await findings({
        "supabase/migrations/20270102000000_better_supabase_upgrade.sql":
          'DROP FUNCTION "api"."edit_note"(uuid, text, text[]);',
        "supabase/migrations/20270101000000_notes.sql": overload(""),
      }),
    ).toHaveLength(1);
  });

  it("reads a project migration named like the library's as the project's", async () => {
    // It replaces a guarded function with a leaking one: the newest
    // definition is the project's, so it is reported.
    const guarded = leaky("edit_note").replace(
      "if v_org is null then",
      "if v_org is null or not public.has_permission(v_org, 'notes.read') then",
    );

    expect(
      await findings({
        "supabase/migrations/20270102000000_better_supabase_upgrade.sql":
          leaky("edit_note"),
        "supabase/migrations/20270101000000_notes.sql": guarded,
      }),
    ).toMatchObject([
      {
        location: {
          file: "supabase/migrations/20270102000000_better_supabase_upgrade.sql",
        },
      },
    ]);

    // A library migration, by its marker or its older header, is not.
    for (const header of [
      "-- @bsb-migration block_upgrade 1.2.3",
      "-- better-supabase upgrade: steps that run before the schema diff.",
    ]) {
      expect(
        await findings({
          "supabase/migrations/20270102000000_steps.sql": `${header}\n${leaky("edit_note")}`,
          "supabase/migrations/20270101000000_notes.sql": guarded,
        }),
      ).toEqual([]);
    }
  });

  it("takes a declarative project's functions from its schema files, not its migrations", async () => {
    // The migration repeats an older body; the schema file holds the guarded one.
    const guarded = leaky("edit_note").replace(
      "if v_org is null then",
      "if v_org is null or not public.has_permission(v_org, 'notes.read') then",
    );

    expect(
      await findings({
        "supabase/schemas/notes.sql": guarded,
        "supabase/migrations/20270101000000_notes.sql": leaky("edit_note"),
      }),
    ).toEqual([]);
    expect(
      await findings({
        "supabase/schemas/notes.sql": leaky("edit_note"),
        "supabase/migrations/20270101000000_notes.sql": guarded,
      }),
    ).toMatchObject([{ location: { file: "supabase/schemas/notes.sql" } }]);
  });

  it("judges each function by its last definition in the migration history", async () => {
    // A cleanup migration that drops several functions in one statement.
    const dropped = await findings({
      "supabase/migrations/20270102000000_cleanup.sql":
        'drop function if exists public.move_note(uuid, text), "public"."edit_note"(uuid, text) cascade;',
      "supabase/migrations/20270101000000_notes.sql": `${leaky("edit_note")}\n${leaky("move_note")}`,
    });

    // A later migration that replaces the leaking body with a guarded one.
    const replaced = await findings({
      "supabase/migrations/20270102000000_guard.sql": leaky(
        "edit_note",
      ).replace(
        "if v_org is null then",
        "if v_org is null or not public.has_permission(v_org, 'notes.read') then",
      ),
      "supabase/migrations/20270101000000_notes.sql": leaky("edit_note"),
    });

    // Still live and still leaking: reported once, at its last definition.
    const live = await findings({
      "supabase/migrations/20270102000000_again.sql": leaky("edit_note"),
      "supabase/migrations/20270101000000_notes.sql": leaky("edit_note"),
    });

    expect(dropped).toEqual([]);
    expect(replaced).toEqual([]);
    expect(live).toMatchObject([
      { location: { file: "supabase/migrations/20270102000000_again.sql" } },
    ]);
  });
});
