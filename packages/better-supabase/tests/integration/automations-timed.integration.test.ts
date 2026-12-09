import { Pool } from "pg";
import { afterAll, describe, expect, it } from "vitest";

import type { FilterQuery, FilterRule } from "../../src/list/index.ts";

import {
  createAutomations,
  createAutomationsAdmin,
  defineRuleFields,
  evaluateRule,
  sqlTransport,
} from "../../src/blocks/automations/index.ts";
import { BlockSession, dbUrl, reachable } from "./block-session.ts";

const live = await reachable();

const contracts = defineRuleFields("contract", {
  status: { type: "select", options: ["draft", "sent", "active"] },
  endDate: { type: "date", columnType: "date" },
  signedAt: { type: "date" },
});

let ids = 0;

function rule(path: string, operator: string, value?: unknown): FilterRule {
  ids += 1;

  return {
    id: `n${String(ids)}`,
    type: "rule",
    path: [path],
    operator,
    ...(value === undefined ? {} : { value }),
  };
}

function group(rules: readonly (FilterRule | FilterQuery)[]): FilterQuery {
  ids += 1;

  return { id: `g${String(ids)}`, type: "group", combinator: "and", rules };
}

const at = Temporal.Instant.from("2026-10-13T10:00:00Z");
const timeZone = "Europe/Amsterdam";

describe.skipIf(!live)("timed and transition rules", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 2 });

  afterAll(() => pool.end());

  it("fires 14 days before the end once, and not for dates already past when enabled", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.install(["organizations", "outbox", "automations"]);
      const owner = await s.user("owner");
      const tenant = await s.organization(owner);

      await s.service();
      const admin = createAutomationsAdmin({ transport: sqlTransport(s.sql) });

      await admin.syncFields(contracts).orThrow();

      const rules = createAutomations({ transport: sqlTransport(s.sql) });

      await s.as(owner);

      const created = await rules
        .upsert({
          organizationId: tenant,
          input: {
            subjectType: "contract",
            name: "Contract ends in 14 days",
            conditions: group([rule("status", "is", "active")]),
            timing: { field: "endDate", offset: -14, unit: "day" },
            actions: [{ kind: "email", config: { toField: "owner" } }],
          },
        })
        .orThrow();

      expect(created.trigger).toBe("contract.due");
      expect(created.timing).toEqual({
        field: "endDate",
        offset: -14,
        unit: "day",
      });
      expect(created.enabled).toBe(false);

      // The rule is turned on at `now`, 2026-10-13 12:00 Amsterdam.
      const records = [
        // due 2026-10-09: before the rule was on, never fires.
        { id: "past", subject: { status: "active", endDate: "2026-10-23" } },
        // due 2026-10-13 00:00 Amsterdam, also before.
        { id: "edge", subject: { status: "active", endDate: "2026-10-27" } },
        // due 2026-10-14: later.
        { id: "soon", subject: { status: "active", endDate: "2026-10-28" } },
        { id: "draft", subject: { status: "draft", endDate: "2026-10-28" } },
        { id: "none", subject: { status: "active", endDate: null } },
      ];

      const preview = await rules
        .preview({
          organizationId: tenant,
          rule: { id: created.id },
          records,
          timeZone,
          at,
        })
        .orThrow();

      expect(
        Object.fromEntries(
          preview.map((entry) => [entry.subjectId, entry.status]),
        ),
      ).toEqual({
        past: "expired",
        edge: "expired",
        soon: "scheduled",
        draft: "no_match",
        none: "no_date",
      });

      await rules.setEnabled({ id: created.id, enabled: true }).orThrow();

      // The database clock is real; the run's clock is `at` and the rule was activated "now"
      // in real time, so move the activation to the run's clock for a deterministic check.
      await s.service();
      await s.rows(
        `update better_supabase.automations set activated_at = $1 where id = $2`,
        [at.toString(), created.id],
      );

      const dayBefore = at.subtract({ hours: 24 });

      expect(
        await admin
          .runTimed({ ruleId: created.id, records, timeZone, at: dayBefore })
          .orThrow(),
      ).toEqual([]);

      // The next day "soon" comes due.
      const next = Temporal.Instant.from("2026-10-14T08:00:00Z");

      const first = await admin
        .runTimed({ ruleId: created.id, records, timeZone, at: next })
        .orThrow();

      expect(first.map((fire) => fire.subjectId)).toEqual(["soon"]);
      expect(first[0]?.occurrence).toBe("2026-10-13T22:00:00Z");

      // A second run, even an overlapping one, fires nothing.
      const again = await admin
        .runTimed({ ruleId: created.id, records, timeZone, at: next })
        .orThrow();

      expect(again).toEqual([]);

      const later = await admin
        .runTimed({
          ruleId: created.id,
          records,
          timeZone,
          at: next.add({ hours: 6 }),
        })
        .orThrow();

      expect(later).toEqual([]);

      // A moved date is a new occurrence and fires once more.
      const moved = [
        { id: "soon", subject: { status: "active", endDate: "2026-10-29" } },
      ];

      const second = await admin
        .runTimed({
          ruleId: created.id,
          records: moved,
          timeZone,
          at: Temporal.Instant.from("2026-10-15T08:00:00Z"),
        })
        .orThrow();

      expect(second.map((fire) => fire.occurrence)).toEqual([
        "2026-10-14T22:00:00Z",
      ]);

      // Events never match a timed rule.
      expect(
        await admin
          .run({
            organizationId: tenant,
            input: {
              subjectType: "contract",
              trigger: "contract.due",
              subject: { status: "active", endDate: "2026-10-28" },
            },
          })
          .orThrow(),
      ).toEqual([]);

      const listed = await admin.timedRules().orThrow();

      expect(listed.map((entry) => entry.id)).toEqual([created.id]);
    } finally {
      await s.close();
    }
  });

  it("checks timing and a transition, and fires a transition only on the change", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.install(["organizations", "outbox", "automations"]);
      const owner = await s.user("owner");
      const tenant = await s.organization(owner);

      await s.service();
      const admin = createAutomationsAdmin({ transport: sqlTransport(s.sql) });

      await admin.syncFields(contracts).orThrow();

      const rules = createAutomations({ transport: sqlTransport(s.sql) });

      await s.as(owner);

      expect(
        (
          await rules.upsert({
            organizationId: tenant,
            input: {
              subjectType: "contract",
              name: "Bad",
              timing: { field: "status", offset: 1, unit: "day" },
            },
          })
        ).error?.hint,
      ).toBe("AUTOMATION_INVALID");
      expect(
        (
          await rules.upsert({
            organizationId: tenant,
            input: {
              subjectType: "contract",
              name: "Bad",
              timing: { field: "nope", offset: 1, unit: "day" },
            },
          })
        ).error?.hint,
      ).toBe("RULE_FIELD_UNKNOWN");

      const transition = await rules
        .upsert({
          organizationId: tenant,
          input: {
            subjectType: "contract",
            trigger: "contract.updated",
            name: "Draft to sent",
            fromConditions: group([rule("status", "is", "draft")]),
            conditions: group([rule("status", "is", "sent")]),
            enabled: true,
          },
        })
        .orThrow();

      await s.service();

      const run = (
        previous: Record<string, unknown> | undefined,
        subject: Record<string, unknown>,
      ) =>
        admin
          .run({
            organizationId: tenant,
            input: {
              subjectType: "contract",
              trigger: "contract.updated",
              subject,
              ...(previous === undefined ? {} : { previous }),
            },
          })
          .orThrow();

      expect(
        (await run({ status: "draft" }, { status: "sent" })).map(
          (match) => match.rule.id,
        ),
      ).toEqual([transition.id]);
      expect(await run({ status: "sent" }, { status: "sent" })).toEqual([]);
      expect(await run({ status: "draft" }, { status: "draft" })).toEqual([]);
      // No previous record: a transition can't match.
      expect(await run(undefined, { status: "sent" })).toEqual([]);

      // The in-memory evaluator agrees.
      for (const [previous, subject] of [
        [{ status: "draft" }, { status: "sent" }],
        [{ status: "sent" }, { status: "sent" }],
        [undefined, { status: "sent" }],
      ] as const) {
        expect(
          evaluateRule(transition, subject, contracts.fields, { now }, previous)
            .matched,
        ).toBe((await run(previous, subject)).length > 0);
      }

      const preview = await rules
        .preview({
          organizationId: tenant,
          rule: { id: transition.id },
          records: [
            {
              id: "a",
              subject: { status: "sent" },
              previous: { status: "draft" },
            },
            {
              id: "b",
              subject: { status: "sent" },
              previous: { status: "sent" },
            },
          ],
        })
        .orThrow();

      expect(preview.map((entry) => [entry.subjectId, entry.status])).toEqual([
        ["a", "fires"],
        ["b", "no_match"],
      ]);
    } finally {
      await s.close();
    }
  });

  it("resolves dynamic date tokens the same way as the TypeScript evaluator", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.install(["organizations", "outbox", "automations"]);
      await s.service();
      await createAutomationsAdmin({ transport: sqlTransport(s.sql) })
        .syncFields(contracts)
        .orThrow();

      const fields = await s.value<object>(
        "better_supabase.rule_field_map('contract')",
      );

      const subjects = [
        { endDate: "2026-10-10", signedAt: "2026-10-13T09:30:00Z" },
        { endDate: "2026-10-13", signedAt: "2026-10-13T11:30:00Z" },
        { endDate: "2026-10-16", signedAt: "2026-10-13T12:00:00Z" },
        { endDate: null, signedAt: null },
      ];

      const cases: readonly (readonly [string, FilterQuery])[] = [
        ["today", group([rule("endDate", "is", "today")])],
        ["today-3d", group([rule("endDate", "is", "today-3d")])],
        ["today+3d", group([rule("endDate", "is_on_or_before", "today+3d")])],
        ["today+1w", group([rule("endDate", "is_before", "today+1w")])],
        [
          "between",
          group([rule("endDate", "between", ["today-3d", "today+3d"])]),
        ],
        ["now", group([rule("signedAt", "is_before", "now")])],
        ["now+2h", group([rule("signedAt", "is_before", "now+2h")])],
        ["now-2h", group([rule("signedAt", "is_after", "now-2h")])],
        ["now-30min", group([rule("signedAt", "is_on_or_after", "now-30min")])],
        [
          "relative hours",
          group([
            rule("signedAt", "is_before", {
              relative: { unit: "hour", offset: 1 },
            }),
          ]),
        ],
        ["date field now+2h", group([rule("endDate", "is", "now+48h")])],
      ];

      for (const [name, conditions] of cases) {
        for (const [index, subject] of subjects.entries()) {
          const sql = await s.value<object>(
            "better_supabase.rule_evaluate($1, $2, $3, $4, $5)",
            [conditions, subject, fields, timeZone, at.toString()],
          );

          const local = evaluateRule(
            { conditions },
            subject,
            contracts.fields,
            { now: at, timeZone },
          );

          expect(sql, `${name} on subject ${String(index)}`).toEqual(local);
        }
      }
    } finally {
      await s.close();
    }
  });
});

const now = at;
