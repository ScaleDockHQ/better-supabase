import { describe, expect, it } from "vitest";

import type { BlockSqlScope } from "../../src/sql/scope.ts";

import { recordLeaks } from "../../src/cli/doctor/record-leaks.ts";
import {
  AUTH_ROLE_SERVICE,
  permissionGuard,
  recordGuard,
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
