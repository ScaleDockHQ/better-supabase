import { describe, expect, it } from "vitest";

import { ALICE, BOOT, withNumbers } from "../../fixtures/numbering.ts";

const LEGAL_A = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
const LEGAL_B = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb";

const DDL = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;

create table public.invoices (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null,
  legal_entity_id uuid,
  currency text not null default 'EUR',
  issued_on date,
  identifier text,
  unique (organization_id, identifier)
);
`;

const ENTITY = {
  invoice: {
    period: "format",
    format: "OLD-{n}",
    rules: true,
    table: "public.invoices",
    column: "identifier",
    tenantColumn: "organization_id",
    periodColumn: "issued_on",
    scopeColumn: "legal_entity_id",
  },
};

const issue = (
  entity: string,
  on: string,
  expected: string,
  currency = "EUR",
): string =>
  `  insert into public.invoices (organization_id, legal_entity_id, issued_on, currency) values ('${ALICE}', '${entity}', '${on}', '${currency}') returning identifier into v_number;
  if v_number is distinct from '${expected}' then
    raise exception 'numbered %, expected ${expected}', v_number;
  end if;`;

const run = (body: string): Promise<void> =>
  withNumbers(ENTITY, DDL, [
    `do $$
declare
  v_number text;
begin
${body}
end;
$$;`,
  ]);

const rule = (priority: number, format: string, extra: string = ""): string =>
  `  perform better_supabase.put_number_rule('${ALICE}', 'invoice', ${String(priority)}, '${format}'${extra});`;

describe("numbering rules in PGlite", BOOT, () => {
  it("numbers by priority from separate counters that reset by period", async () => {
    await expect(
      run(`${rule(10, "A-{YYYY}-#####", `, '${LEGAL_A}'`)}
${rule(100, "INV-{YYYY}-#####")}
${issue(LEGAL_A, "2026-03-01", "A-2026-00001")}
${issue(LEGAL_B, "2026-03-01", "INV-2026-00001")}
${issue(LEGAL_A, "2026-03-02", "A-2026-00002")}
${issue(LEGAL_B, "2026-03-02", "INV-2026-00002")}
${issue(LEGAL_A, "2027-01-02", "A-2027-00001")}
${issue(LEGAL_B, "2027-01-02", "INV-2027-00001")}`),
    ).resolves.toBeUndefined();
  });

  it("matches field conditions, fills field placeholders and keeps a counter per value", async () => {
    await expect(
      run(`${rule(1, "{field:currency}-{YY}{MM}-##", `, null, '{"currency": "USD"}'::jsonb, 'format'`)}
${issue(LEGAL_A, "2026-03-01", "USD-2603-01", "USD")}
${issue(LEGAL_A, "2026-03-02", "USD-2603-02", "USD")}
${issue(LEGAL_A, "2026-04-02", "USD-2604-01", "USD")}
${issue(LEGAL_A, "2026-03-03", "OLD-1")}`),
    ).resolves.toBeUndefined();
  });

  it("leaves a gap-free counter when an insert rolls back", async () => {
    await expect(
      run(`${rule(100, "INV-#####")}
${issue(LEGAL_A, "2026-03-01", "INV-00001")}
  begin
    insert into public.invoices (organization_id, legal_entity_id, issued_on) values ('${ALICE}', '${LEGAL_A}', '2026-03-02');
    raise exception 'undo';
  exception when raise_exception then
    null;
  end;
${issue(LEGAL_A, "2026-03-03", "INV-00002")}`),
    ).resolves.toBeUndefined();
  });

  it("refuses a pattern without one counter", async () => {
    await expect(run(rule(1, "INV-{YYYY}"))).rejects.toThrow(
      /exactly one counter/,
    );
  });

  it("skips disabled rules and falls back to the entity format", async () => {
    await expect(
      run(`${rule(1, "X-#####", ", null, '{}'::jsonb, 'format', '', false")}
${issue(LEGAL_A, "2026-03-01", "OLD-1")}`),
    ).resolves.toBeUndefined();
  });
});
