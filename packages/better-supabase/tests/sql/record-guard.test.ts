import { describe, expect, it } from "vitest";

import type { BlockSqlScope } from "../../src/sql/scope.ts";

import { recordLeaks } from "../../src/cli/doctor/record-leaks.ts";
import {
  AUTH_ROLE_SERVICE,
  branchOnFound,
  loadRecord,
  loadRecordUnguarded,
  permissionGuard,
  recordGuard,
  requireRow,
  requireTouched,
  whenAbsent,
  whenUntouched,
} from "../../src/sql/record-guard.ts";

// SAFETY: the guards call only `can`.
const scope = {
  can: (id: string, permission: string) => `app.can(${id}, ${permission})`,
} as unknown as BlockSqlScope;

const MISSING =
  "raise exception 'note not found' using errcode = 'P0002', hint = 'NOTE_NOT_FOUND';";

const FORBIDDEN =
  "raise exception 'not allowed' using errcode = '42501', hint = 'NOTE_FORBIDDEN';";

const guarded = (
  guard: string,
): string => `create function app.edit_note(note uuid) returns void
language plpgsql security definer as $$
declare
  v_org uuid;
begin
  select n.org into v_org from app.notes n where n.id = edit_note.note;
  if v_org is null then
    ${MISSING}
  end if;
  ${guard}
end $$;`;

describe("recordGuard", () => {
  const options = {
    scope,
    tenant: "v_org",
    read: "'notes.read'",
    write: "'notes.write'",
    missing: MISSING,
    forbidden: FORBIDDEN,
    service: AUTH_ROLE_SERVICE,
  };

  it("answers a caller who can't read as missing, then refuses a reader without the write permission", () => {
    expect(recordGuard(options))
      .toBe(`if not (auth.role() = 'service_role' or app.can(v_org, 'notes.read')) then
    ${MISSING}
  end if;
  if not (auth.role() = 'service_role' or app.can(v_org, 'notes.write')) then
    ${FORBIDDEN}
  end if;`);
  });

  it("renders the read check alone for a function that only reads", () => {
    expect(recordGuard({ ...options, write: options.read })).toBe(
      permissionGuard({
        scope,
        tenant: "v_org",
        permission: "'notes.read'",
        refused: MISSING,
        service: AUTH_ROLE_SERVICE,
      }),
    );
  });

  it("hides the record with a read test other than a permission, such as membership", () => {
    const member = recordGuard({
      ...options,
      read: { test: (tenant) => `${tenant} in (select app.my_orgs())` },
    });

    expect(member)
      .toBe(`if not (auth.role() = 'service_role' or v_org in (select app.my_orgs())) then
    ${MISSING}
  end if;
  if not (auth.role() = 'service_role' or app.can(v_org, 'notes.write')) then
    ${FORBIDDEN}
  end if;`);
    expect(recordLeaks(guarded(member))).toEqual([]);
    expect(recordGuard({ ...options, write: undefined })).not.toContain(
      "notes.write",
    );
  });

  it("leaves nothing for doctor's BS125 check to report, where a bare permission guard does", () => {
    const bare = permissionGuard({
      scope,
      tenant: "v_org",
      permission: "'notes.write'",
      refused: FORBIDDEN,
      service: AUTH_ROLE_SERVICE,
    });

    expect(recordLeaks(guarded(recordGuard(options)))).toEqual([]);
    expect(recordLeaks(guarded(bare))).toHaveLength(1);
  });
});

describe("the not-found helpers", () => {
  const lookup =
    "select o.org into v_org from app.notes o where o.id = edit_note.note;";

  const guard = "-- the guard";

  it("loadRecord renders the lookup, the missing branch and the guard", () => {
    expect(loadRecord(lookup, MISSING, guard)).toBe(`${lookup}
  if not found then
    ${MISSING}
  end if;
  ${guard}`);
  });

  it("indents every line by the column of the statement", () => {
    expect(loadRecord(lookup, MISSING, guard, 4)).toBe(`${lookup}
    if not found then
      ${MISSING}
    end if;
    ${guard}`);
    expect(loadRecordUnguarded(lookup, MISSING, "own row", 6)).toBe(`${lookup}
      if not found then
        ${MISSING}
      end if;`);
    expect(requireTouched("update app.notes set x = 1;", MISSING, 4))
      .toBe(`update app.notes set x = 1;
    if not found then
      ${MISSING}
    end if;`);
  });

  it("loadRecordUnguarded renders no guard and nothing for its reason", () => {
    const sql = loadRecordUnguarded(lookup, MISSING, "organization argument");

    expect(sql).toBe(`${lookup}
  if not found then
    ${MISSING}
  end if;`);
    expect(sql).not.toContain("organization argument");
  });

  it("requireTouched branches on the write it wraps", () => {
    expect(requireTouched("update app.notes set x = 1;", MISSING))
      .toBe(`update app.notes set x = 1;
  if not found then
    ${MISSING}
  end if;`);
  });

  it("whenUntouched, whenAbsent and requireRow render the same branch with their own branch body", () => {
    const create = "insert into app.notes (id) values (edit_note.note);";

    expect(whenUntouched("update app.notes set x = 1;", create))
      .toBe(`update app.notes set x = 1;
  if not found then
    ${create}
  end if;`);
    expect(whenAbsent(lookup, create, 4)).toBe(`${lookup}
    if not found then
      ${create}
    end if;`);
    expect(requireRow("perform 1 from app.notes for update;", MISSING))
      .toBe(`perform 1 from app.notes for update;
  if not found then
    ${MISSING}
  end if;`);
  });

  it("branchOnFound writes the missing arm and then the caller's own remaining arms", () => {
    expect(
      branchOnFound(
        lookup,
        MISSING,
        "  else\n    update app.notes set x = 1;\n  end if;",
      ),
    ).toBe(`${lookup}
  if not found then
    ${MISSING}
  else
    update app.notes set x = 1;
  end if;`);
    expect(branchOnFound(lookup, MISSING, "    end if;", 4)).toBe(`${lookup}
    if not found then
      ${MISSING}
    end if;`);
  });
});
