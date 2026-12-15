import { Pool } from "pg";
import { afterAll, describe, expect, it } from "vitest";

import type { BlockSqlLayout } from "../../src/sql/module-types.ts";

import { createBillableTime } from "../../src/blocks/billable-time/index.ts";
import { createBookings } from "../../src/blocks/bookings/index.ts";
import { createContacts } from "../../src/blocks/contacts/index.ts";
import { createSickLeave } from "../../src/blocks/sick-leave/index.ts";
import { createSla } from "../../src/blocks/sla/index.ts";
import { money } from "../../src/commerce/money.ts";
import { withBlockSubjects } from "../../src/config/block-subjects.ts";
import { sqlTransport } from "../../src/core/block-transport.ts";
import { moduleBody } from "../../src/sql/render.ts";
import { upgradePlan } from "../../src/sql/upgrade.ts";
import { BlockSession, dbUrl, reachable } from "./block-session.ts";

const live = await reachable();

/**
 * SQL that puts a basis point column back the way the version before stored it:
 * a percentage under its old name, with its old check.
 */
const asPercent = (
  table: string,
  column: string,
  was: string,
  type: string,
  check: string,
): string => `
  set constraints all immediate;
  do $$
  declare v_name text;
  begin
    for v_name in
      select k.conname from pg_constraint k
      join pg_attribute a on a.attrelid = k.conrelid and a.attnum = any (k.conkey)
      where k.conrelid = 'better_supabase.${table}'::regclass and k.contype = 'c' and a.attname = '${column}'
    loop
      execute format('alter table better_supabase.${table} drop constraint %I', v_name);
    end loop;
  end $$;
  alter table better_supabase.${table} alter column ${column} drop default;
  alter table better_supabase.${table} alter column ${column} type ${type} using ${column} / 100.0;
  alter table better_supabase.${table} rename column ${column} to ${was};
  alter table better_supabase.${table} add check (${check});`;

/** Runs the upgrade twice, since a plan may be applied again, and renders. */
async function upgrade(
  s: BlockSession,
  module: string,
  version: number,
  layout: BlockSqlLayout = {},
): Promise<void> {
  const [plan] = upgradePlan([{ module, version }], layout);

  expect(plan!.steps).toHaveLength(1);

  // A migration starts with no checked constraints left over from the setup.
  await s.client.query("set constraints all deferred");
  await s.client.query(plan!.steps[0]!.sql);
  await s.client.query(plan!.steps[0]!.sql);
  await s.client.query(moduleBody(module, { ...layout, rerunnable: true })!);
}

describe.skipIf(!live)(
  "stored values follow the data conventions on upgrade",
  () => {
    const pool = new Pool({ connectionString: dbUrl, max: 1 });

    afterAll(() => pool.end());

    const run = async (
      modules: readonly string[],
      layout: BlockSqlLayout,
      check: (s: BlockSession) => Promise<void>,
    ) => {
      const s = await BlockSession.open(pool);

      try {
        await s.install(modules, layout);
        await check(s);
      } finally {
        await s.close();
      }
    };

    it("does not bill a threshold again that was billed before billable-time 2", async () => {
      const layout: BlockSqlLayout = {
        subjects: withBlockSubjects({}, ["contacts"], {}),
      };

      const modules = [
        "organizations",
        "outbox",
        "subjects",
        "relations",
        "contacts",
        "approvals",
        "time-entries",
        "invoices",
        "billable-time",
      ];

      await run(modules, layout, async (s) => {
        const owner = await s.user("owner");
        const tenant = await s.organization(owner);

        const billing = createBillableTime({
          transport: sqlTransport(s.sql),
          tenant,
        });

        const thresholds = [1250, 5000, 10_000];

        await s.as(owner);

        const company = await createContacts({ transport: sqlTransport(s.sql) })
          .saveCompany({ organizationId: tenant, input: { name: "Acme" } })
          .orThrow();

        const ref = { type: "company", id: company.id };

        for (const thresholdBps of thresholds) {
          await billing
            .saveChargeRule({
              input: {
                name: `At ${String(thresholdBps)}`,
                kind: "fixed_fee",
                trigger: "percent",
                ref,
                thresholdBps,
                amount: money(1000n, "EUR"),
              },
            })
            .orThrow();
        }

        await billing
          .fireCharges({ trigger: "percent", ref, thresholdBps: 5000 })
          .orThrow();

        await s.client.query("reset role");
        await s.client.query(`
        ${asPercent("billing_charge_rules", "threshold_bps", "percent", "numeric(5, 2)", "percent > 0 and percent <= 100")}
        update better_supabase.billing_charges set trigger_key = 'percent:company:${company.id}:' || (regexp_replace(trigger_key, '^.*:', '')::numeric / 100)::numeric(5, 2)::text;
        drop function better_supabase.generate_charges;
        create function better_supabase.generate_charges(uuid, text, text, text, numeric, date, text, text, text, bigint, text, uuid) returns integer language sql as 'select 0';
      `);

        const keys = () =>
          s.rows(
            "select trigger_key from better_supabase.billing_charges where tenant_id = $1 order by 1",
            [tenant],
          );

        expect(await keys()).toEqual([
          { trigger_key: `percent:company:${company.id}:12.50` },
          { trigger_key: `percent:company:${company.id}:50.00` },
        ]);

        await upgrade(s, "billable-time", 1, layout);

        expect(await keys()).toEqual([
          { trigger_key: `percent:company:${company.id}:1250` },
          { trigger_key: `percent:company:${company.id}:5000` },
        ]);

        await s.as(owner);

        expect(
          (await billing.chargeRules().orThrow())
            .map((rule) => rule.thresholdBps)
            .toSorted((a, b) => a! - b!),
        ).toEqual(thresholds);

        // The same progress again creates nothing; further progress bills the
        // one threshold that was not reached before.
        await billing
          .fireCharges({ trigger: "percent", ref, thresholdBps: 5000 })
          .orThrow();

        expect(await billing.charges().orThrow()).toHaveLength(2);

        await billing
          .fireCharges({ trigger: "percent", ref, thresholdBps: 10_000 })
          .orThrow();

        expect(await billing.charges().orThrow()).toHaveLength(3);
      });
    });

    it("converts the share of work out of stored sick leave", async () => {
      await run(["organizations", "sick-leave"], {}, async (s) => {
        const owner = await s.user("owner");
        const tenant = await s.organization(owner);

        const sick = createSickLeave({
          transport: sqlTransport(s.sql),
          tenant,
        });

        await s.as(owner);

        const absence = await sick.report({}).orThrow();

        await sick.update({ caseId: absence.id, absenceBps: 5000 }).orThrow();

        await s.client.query("reset role");
        await s.client.query(`
        ${asPercent("sick_leave_cases", "absence_bps", "percent", "integer", "percent between 1 and 100")}
        ${asPercent("sick_leave_updates", "absence_bps", "percent", "integer", "percent between 1 and 100")}
        drop function better_supabase.update_sick_leave;
        create function better_supabase.update_sick_leave(case_id uuid, percent integer, expected_return_on date, note text, on_date date) returns jsonb language sql as 'select null::jsonb';
      `);

        await upgrade(s, "sick-leave", 1);
        await s.as(owner);

        const read = await sick.get(absence.id).orThrow();

        expect(read.absenceBps).toBe(5000);
        expect(read.updates.map((update) => update.absenceBps)).toEqual([
          10_000, 5000,
        ]);

        // The default and the check moved along with the column.
        const changed = await sick
          .update({ caseId: absence.id, absenceBps: 7500 })
          .orThrow();

        expect(changed.absenceBps).toBe(7500);
        expect(
          (await sick.update({ caseId: absence.id, absenceBps: 10_001 })).ok,
        ).toBe(false);
      });
    });

    it("converts the auto-confirm share of a booking policy", async () => {
      await run(["organizations", "bookings"], {}, async (s) => {
        const owner = await s.user("owner");
        const tenant = await s.organization(owner);

        const bookings = createBookings({
          transport: sqlTransport(s.sql),
          tenant,
        });

        const [service] = await s.rows<{ id: string }>(
          "insert into better_supabase.booking_services (tenant_id, name, duration) values ($1, 'Table', '1 hour') returning id",
          [tenant],
        );

        const id = service!.id;

        await s.as(owner);
        await bookings
          .savePolicy({ serviceId: id, policy: { autoConfirmBps: 6000 } })
          .orThrow();

        await s.client.query("reset role");
        await s.client.query(
          asPercent(
            "booking_policies",
            "auto_confirm_bps",
            "auto_confirm_percent",
            "integer",
            "auto_confirm_percent between 0 and 100",
          ),
        );

        await upgrade(s, "bookings", 2);
        await s.as(owner);

        expect((await bookings.policy(id).orThrow()).autoConfirmBps).toBe(6000);
      });
    });

    it("keeps a fired escalation step fired after its share is converted", async () => {
      await run(["organizations", "sla"], {}, async (s) => {
        const owner = await s.user("owner");
        const tenant = await s.organization(owner);
        const sla = createSla({ transport: sqlTransport(s.sql), tenant });

        await s.as(owner);

        const policy = await sla
          .savePolicy({
            subjectType: "ticket",
            name: "Default",
            resolutionMinutes: 60,
            warnAtBps: 9000,
            escalations: [
              { atBps: 5000, action: "notify" },
              { atBps: 15_000, action: "page" },
            ],
          })
          .orThrow();

        await s.client.query("reset role");
        await s.client.query(
          `insert into better_supabase.sla_clocks (tenant_id, policy_id, subject_type, subject_id, metric, started_at, due_at)
         values ($1, $2, 'ticket', 't1', 'resolution', now() - interval '40 minutes', now() + interval '20 minutes')`,
          [tenant, policy.id],
        );

        const fired = () =>
          s.rows(
            "select at_bps, action from better_supabase.sla_escalations where tenant_id = $1 order by 1",
            [tenant],
          );

        await s.service();
        await sla.check().orThrow();

        expect(await fired()).toEqual([{ at_bps: 5000, action: "notify" }]);

        await s.client.query("reset role");
        await s.client.query(`
        ${asPercent("sla_policies", "warn_at_bps", "warn_at_percent", "smallint", "warn_at_percent between 1 and 99")}
        ${asPercent("sla_escalations", "at_bps", "at_percent", "integer", "at_percent > 0")}
        update better_supabase.sla_policies set escalations = '[{"at": 50, "action": "notify"}, {"at": 150, "action": "page"}]' where escalations <> '[]'::jsonb;
      `);

        await upgrade(s, "sla", 1);

        expect(
          await s.rows(
            "select warn_at_bps, escalations from better_supabase.sla_policies where id = $1",
            [policy.id],
          ),
        ).toEqual([
          {
            warn_at_bps: 9000,
            escalations: [
              { atBps: 5000, action: "notify" },
              { atBps: 15_000, action: "page" },
            ],
          },
        ]);

        await s.service();
        await sla.check().orThrow();

        expect(await fired()).toEqual([{ at_bps: 5000, action: "notify" }]);
      });
    });

    it("lowercases the holder emails of passes stored before passes 3", async () => {
      await run(["organizations", "passes"], {}, async (s) => {
        const tenant = await s.organization(await s.user("owner"));

        await s.client.query(
          "alter table better_supabase.passes drop constraint bsb_passes_holder_email_lower",
        );
        await s.client.query(
          "insert into better_supabase.passes (tenant_id, holder_email, nonce) values ($1, 'Ada@Example.test', 'nonce-1'), ($1, null, 'nonce-2')",
          [tenant],
        );
        await s.client.query("set constraints all immediate");
        await upgrade(s, "passes", 2);

        expect(
          await s.rows(
            "select holder_email from better_supabase.passes where tenant_id = $1 order by nonce",
            [tenant],
          ),
        ).toEqual([
          { holder_email: "ada@example.test" },
          { holder_email: null },
        ]);
        await expect(
          s.client.query(
            "update better_supabase.passes set holder_email = 'Bob@Example.test' where tenant_id = $1",
            [tenant],
          ),
        ).rejects.toThrow("bsb_passes_holder_email_lower");
      });
    });
  },
);
