import { describe, expect, it } from "vitest";

import {
  AUDIT_EXCERPT,
  mayChangeAudits,
  statementChangesAudits,
} from "../../src/cli/audit-registrations.ts";
import { excerptOf } from "../../src/cli/schema-reader/index.ts";
import { auditRegistrationsOf } from "../helpers/facts.ts";

const file = (text: string) => ({ text });

describe("auditRegistrations", () => {
  it("reads named and positional lists, quoted names and arrays", async () => {
    expect(
      await auditRegistrationsOf([
        file(`
select better_supabase.audit('public.customers', ignore => '{updated_at}', redact => '{kvk}');
select better_supabase.audit('notes', '{updated_at,"Body"}'::text[]);
select better_supabase.audit('crm."Deals"', redact := array['secret']::text[], category => 'sales');
`),
      ]),
    ).toEqual([
      { target: "crm.Deals", ignore: [], redact: ["secret"] },
      { target: "public.customers", ignore: ["updated_at"], redact: ["kvk"] },
      { target: "public.notes", ignore: ["updated_at", "Body"], redact: [] },
    ]);
  });

  it("reads a deferrable constraint trigger as a registration", async () => {
    expect(
      await auditRegistrationsOf([
        file(
          `create constraint trigger bsb_audit after insert or update or delete on better_supabase.tasks deferrable initially deferred for each row execute function better_supabase.audit_row_change('{"ignore":["updated_at"],"redact":[]}');`,
        ),
      ]),
    ).toEqual([
      { target: "better_supabase.tasks", ignore: ["updated_at"], redact: [] },
    ]);
  });

  it("lets a later call replace an earlier one and unaudit remove it", async () => {
    expect(
      await auditRegistrationsOf([
        file(
          "select better_supabase.audit('public.a');\nselect better_supabase.audit('public.b');",
        ),
        file(
          "select better_supabase.audit('public.a', ignore => '{x}');\nselect better_supabase.unaudit('public.b');",
        ),
      ]),
    ).toEqual([{ target: "public.a", ignore: ["x"], redact: [] }]);
  });

  it("treats a later drop table like unaudit and keeps a table audited again", async () => {
    expect(
      await auditRegistrationsOf([
        file(`
select better_supabase.audit('public.a');
select better_supabase.audit('public.b');
select better_supabase.audit('crm."Deals"');
select better_supabase.audit('public.c');
`),
        file(`
drop table public.a;
DROP TABLE IF EXISTS b, crm . "Deals" cascade;
drop table public.c;
create table public.c (id int primary key);
select better_supabase.audit('public.c', ignore => '{x}');
`),
      ]),
    ).toEqual([{ target: "public.c", ignore: ["x"], redact: [] }]);
  });

  it("treats a drop table inside a do block as a drop", async () => {
    expect(
      await auditRegistrationsOf([
        file(`
select better_supabase.audit('better_supabase.comments', target_type => 'comment', deferred => true);
select better_supabase.audit('better_supabase.messages');
select better_supabase.audit('public.notes');
select better_supabase.audit('public."Kept"');
`),
        file(`
set search_path = crm;
do $$
begin
  if to_regclass('better_supabase.comments') is not null then
    insert into better_supabase.messages (id) select id from better_supabase.comments;
    drop table better_supabase.comments cascade;
    DROP TABLE IF EXISTS public . notes, notes;
  end if;
  execute format('drop table %I', 'Kept');
end;
$$;
`),
      ]),
    ).toEqual([
      { target: "better_supabase.messages", ignore: [], redact: [] },
      { target: "public.Kept", ignore: [], redact: [] },
    ]);
  });

  it("treats a dropped bsb_audit trigger as unaudit", async () => {
    expect(
      await auditRegistrationsOf([
        file(
          "select better_supabase.audit('better_supabase.flags');\nselect better_supabase.audit('public.notes');",
        ),
        file(
          "drop trigger if exists bsb_audit on better_supabase.flags;\ndrop trigger other on public.notes;",
        ),
      ]),
    ).toEqual([{ target: "public.notes", ignore: [], redact: [] }]);
  });

  it("reads a cast target and skips a trigger whose settings are not an object", async () => {
    expect(
      await auditRegistrationsOf([
        file(`
select better_supabase.audit('public.casted'::regclass, ignore => 'updated_at');
create trigger bsb_audit after insert on public.broken for each row execute function better_supabase.audit_row_change('{not json');
create trigger bsb_audit after insert on public.scalar for each row execute function better_supabase.audit_row_change('1');
create trigger bsb_audit after insert on public.plain for each row execute function better_supabase.audit_row_change();
`),
      ]),
    ).toEqual([{ target: "public.plain", ignore: [], redact: [] }]);
  });

  it("skips an array with a non-literal element and reads only list settings", async () => {
    expect(
      await auditRegistrationsOf([
        file(`
select better_supabase.audit('public.dynamic', ignore => array['a', some_column]);
select better_supabase.audit('public.extra', '{a}', true, '{b}', 'ignored');
create trigger bsb_audit after insert on public.flat for each row execute function better_supabase.audit_row_change('{"ignore":"x","redact":["r",1]}');
`),
      ]),
    ).toEqual([
      { target: "public.extra", ignore: ["a"], redact: ["b"] },
      { target: "public.flat", ignore: [], redact: ["r"] },
    ]);
  });

  it("moves a registration to the new name of a renamed table", async () => {
    expect(
      await auditRegistrationsOf([
        file(`
select better_supabase.audit('public.template_workflows', ignore => '{updated_at}');
select better_supabase.audit('crm."Old Deals"', redact => '{secret}');
select better_supabase.audit('public.kept');
`),
        file(`
alter table public.template_workflows rename to template_automations;
ALTER TABLE IF EXISTS ONLY crm."Old Deals" RENAME TO "Deals";
alter table public.kept rename column a to b;
alter table public.unaudited rename to other;
`),
      ]),
    ).toEqual([
      { target: "crm.Deals", ignore: [], redact: ["secret"] },
      { target: "public.kept", ignore: [], redact: [] },
      {
        target: "public.template_automations",
        ignore: ["updated_at"],
        redact: [],
      },
    ]);
  });

  it("skips comments, the module's own definitions and non-literal arguments", async () => {
    expect(
      await auditRegistrationsOf([
        file(`
-- select better_supabase.audit('public.commented');
/* select better_supabase.audit('public.block'); */
create or replace function better_supabase.audit(target regclass, ignore text[] default '{}')
returns void language sql as $$ select 1 $$;
revoke execute on function better_supabase.unaudit(regclass) from public;
select better_supabase.audit(format('%I.%I', 'public', 't'));
select better_supabase.audit('public.dynamic', ignore => columns_of('x'));
`),
      ]),
    ).toEqual([]);
  });
});

describe("auditRegistrations of static triggers", () => {
  it("reads a bsb_audit trigger with a when clause", async () => {
    expect(
      await auditRegistrationsOf([
        {
          text: `create trigger bsb_audit after insert or update or delete on public.invoices
  for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore": ["updated_at"], "redact": []}');`,
        },
      ]),
    ).toEqual([
      { target: "public.invoices", ignore: ["updated_at"], redact: [] },
    ]);
  });

  it("reads bsb_audit triggers that pass their settings to audit_row_change", async () => {
    expect(
      await auditRegistrationsOf([
        {
          text: `create trigger bsb_audit after insert or update or delete on public.invoices
  for each row execute function better_supabase.audit_row_change('{"ignore": ["updated_at"], "redact": ["iban"], "event_prefix": "invoice"}');
create trigger bsb_audit after insert or update or delete on "Billing"."Plans"
  for each row execute function better_supabase.audit_row_change();
create trigger other after insert on public.skipped
  for each row execute function better_supabase.audit_row_change();
create trigger bsb_audit after insert on public.broken
  for each row execute function better_supabase.audit_row_change('not json');`,
        },
        { text: "select better_supabase.unaudit('Billing.\"Plans\"');" },
        {
          text: "select better_supabase.audit('public.invoices', ignore => '{seen_at}');",
        },
      ]),
    ).toEqual([
      { target: "Billing.Plans", ignore: [], redact: [] },
      { target: "public.invoices", ignore: ["seen_at"], redact: [] },
    ]);
  });

  it("reads the settings of a bsb_audit_stmt trigger", async () => {
    expect(
      await auditRegistrationsOf([
        {
          text: `create trigger bsb_audit_stmt_insert after insert on public.orders
  referencing new table as new_rows
  for each statement
  when (better_supabase.import_run() is null)
  execute function better_supabase.audit_statement_change('{"ignore": ["updated_at"], "redact": ["token"]}');
create trigger bsb_audit_stmt_update after update on public.orders
  referencing old table as old_rows new table as new_rows
  for each statement
  execute function better_supabase.audit_statement_change('{"ignore": ["updated_at"], "redact": ["token"]}');
create trigger bsb_audit_stmt_delete after delete on public.orders
  referencing old table as old_rows
  for each statement
  execute function better_supabase.audit_statement_change('{"ignore": ["updated_at"], "redact": ["token"]}');`,
        },
      ]),
    ).toEqual([
      { target: "public.orders", ignore: ["updated_at"], redact: ["token"] },
    ]);
  });
});

/**
 * Statements no audit reader needs, around the events, with words the statement
 * tests look for inside bodies, strings and comments.
 */
const NOISE = `
create table public.noise (id int, note text default 'drop table public.a; rename to x');
-- drop table public.a;
/* select better_supabase.unaudit('public.a'); */
alter table public.noise drop constraint if exists noise_pkey;
alter table public.noise rename column note to remark;
create function public.helper() returns trigger language plpgsql set search_path = '' as $$
begin
  perform better_supabase.audit('public.a');
  drop table if exists public.a;
  execute 'create trigger bsb_audit after insert on public.a for each row execute function better_supabase.audit_row_change()';
  return new;
end;
$$;
create policy "drop table" on public.noise using (true);
`;

/** Each scenario is a list of migrations, oldest first. */
const SCENARIOS: readonly (readonly string[])[] = [
  [
    "select better_supabase.audit('public.a');\nselect better_supabase.audit('public.b');",
    "select better_supabase.audit('public.a', ignore => '{x}');\nselect better_supabase.unaudit('public.b');",
  ],
  [
    "select better_supabase.audit('public.a');\nselect better_supabase.audit('crm.\"Deals\"');\nselect better_supabase.audit('public.c');",
    "drop table public.a;\nDROP /* both */ TABLE IF EXISTS crm . \"Deals\" cascade;\ndrop table public.c;\ncreate table public.c (id int primary key);\nselect better_supabase.audit('public.c', ignore => '{x}');",
  ],
  [
    "select better_supabase.audit('better_supabase.comments');\nselect better_supabase.audit('public.notes');",
    "set search_path = crm;\ndo $$\nbegin\n  drop table better_supabase.comments cascade;\n  DROP TABLE IF EXISTS public . notes, notes;\nend;\n$$;",
  ],
  [
    "select better_supabase.audit('better_supabase.flags');\nselect better_supabase.audit('public.notes');",
    "drop trigger if exists bsb_audit on better_supabase.flags;\ndrop trigger other on public.notes;",
  ],
  [
    "select better_supabase.audit('public.template_workflows', ignore => '{updated_at}');\nselect better_supabase.audit('crm.\"Old Deals\"', redact => '{secret}');",
    'alter table public.template_workflows rename to template_automations;\nALTER TABLE IF EXISTS ONLY crm."Old Deals" RENAME TO "Deals";',
    "alter table public.template_automations rename -- moved again\n  to workflows;",
  ],
  [
    "create trigger bsb_audit after insert on public.t for each row execute function better_supabase.audit_row_change('{\"ignore\":[\"a\"]}');\ncreate trigger bsb_audit_stmt_insert after insert on public.s referencing new table as rows for each statement execute function better_supabase.audit_statement_change('{}');",
    'set local search_path = app;\ncreate or replace trigger bsb_audit after update on t for each row execute function better_supabase.audit_row_change(\'{"redact":["b"]}\');',
    "drop trigger bsb_audit_stmt_insert on public.s;",
  ],
  [
    "set search_path = crm;\nselect better_supabase.audit('deals');\nwith x as (select 1) select better_supabase.audit('public.with_cte');",
    "drop table deals;\nselect better_supabase.unaudit(target => 'public.with_cte');",
  ],
];

describe("auditRegistrations over excerpts", () => {
  it("reads the same registrations from the kept statements as from the whole files", async () => {
    let found = 0;

    for (const scenario of SCENARIOS) {
      const whole = scenario.map((text) => file(`${NOISE}\n${text}\n${NOISE}`));

      const excerpts = await Promise.all(
        whole.map(async (each) =>
          file(
            await excerptOf(each.text, AUDIT_EXCERPT, statementChangesAudits),
          ),
        ),
      );

      expect(whole.every((each) => mayChangeAudits(each.text))).toBe(true);
      expect(excerpts.every((each) => !each.text.includes("noise"))).toBe(true);

      const expected = await auditRegistrationsOf(whole);

      found += expected.length;

      expect(await auditRegistrationsOf(excerpts)).toEqual(expected);
    }

    expect(found).toBeGreaterThan(4);
  });

  it("keeps no statement of a file without an event", async () => {
    expect(await excerptOf(NOISE, AUDIT_EXCERPT, statementChangesAudits)).toBe(
      "",
    );
    expect(mayChangeAudits("create table public.t (id int);")).toBe(false);
  });
});
