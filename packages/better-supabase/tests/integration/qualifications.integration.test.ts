import { Pool } from "pg";
import { afterAll, describe, expect, it } from "vitest";

import type { Result } from "../../src/core/result.ts";

import { createQualifications } from "../../src/blocks/qualifications/index.ts";
import { sqlTransport } from "../../src/core/block-transport.ts";
import { BlockSession, dbUrl, reachable } from "./block-session.ts";

const live = await reachable();

const MODULES = ["organizations", "outbox", "notifications", "qualifications"];

const hint = (result: Result<unknown>): string =>
  result.ok ? "ok" : (result.error.hint ?? result.error.message);

const today = (): Temporal.PlainDate => Temporal.Now.plainDateISO("UTC");

describe.skipIf(!live)("qualifications", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 2 });

  afterAll(() => pool.end());

  it("reports gaps, qualified holders and expiry for a required licence", async () => {
    const s = await BlockSession.open(pool);

    try {
      const owner = await s.user("owner");
      const driver = await s.user("driver");
      const outsider = await s.user("outsider");
      await s.install(MODULES);
      const org = await s.organization(owner, { member: driver });

      const qualifications = createQualifications({
        transport: sqlTransport(s.sql),
      });

      await s.as(owner);

      const forklift = await qualifications
        .saveType({
          organizationId: org,
          input: {
            key: "forklift",
            name: "Forklift licence",
            holderTypes: ["member"],
            validForMonths: 12,
          },
        })
        .orThrow();

      expect(
        await qualifications
          .saveType({
            organizationId: org,
            input: {
              key: "bad",
              name: "Bad",
              holderTypes: ["member"],
              validForMonths: 300,
            },
          })
          .then(hint),
      ).toBe("QUALIFICATION_TYPE_INVALID");

      await qualifications
        .addRequirement({
          typeId: forklift.id,
          targetType: "role",
          targetValue: "member",
        })
        .orThrow();

      expect(
        await qualifications.gaps({ organizationId: org }).orThrow(),
      ).toEqual([
        expect.objectContaining({
          holderId: driver.id,
          typeKey: "forklift",
          status: "missing",
        }),
      ]);

      await s.as(driver);

      expect(
        await qualifications
          .grant({
            organizationId: org,
            input: {
              typeKey: "forklift",
              holderType: "member",
              holderId: driver.id,
            },
          })
          .then(hint),
      ).toBe("QUALIFICATION_FORBIDDEN");
      expect(
        await qualifications.gaps({ organizationId: org }).then(hint),
      ).toBe("QUALIFICATION_FORBIDDEN");

      await s.as(owner);

      const grantedOn = today().subtract({ days: 350 });

      const holding = await qualifications
        .grant({
          organizationId: org,
          input: {
            typeKey: "forklift",
            holderType: "member",
            holderId: driver.id,
            grantedOn,
          },
        })
        .orThrow();

      expect(holding).toMatchObject({ source: "manual", status: "expiring" });
      expect(holding.expiresOn?.toString()).toBe(
        grantedOn.add({ months: 12 }).toString(),
      );
      expect(
        await qualifications
          .qualifiedHolders({ organizationId: org, typeKey: "forklift" })
          .orThrow(),
      ).toEqual([driver.id]);
      expect(
        await qualifications
          .qualifiedHolders({
            organizationId: org,
            typeKey: "forklift",
            on: today().add({ days: 60 }),
          })
          .orThrow(),
      ).toEqual([]);

      await s.as(driver);

      expect(
        await qualifications
          .gaps({ organizationId: org, holderId: driver.id })
          .orThrow(),
      ).toEqual([expect.objectContaining({ status: "expiring" })]);
      expect(
        await qualifications
          .of({ holderType: "member", holderId: driver.id })
          .orThrow(),
      ).toEqual([expect.objectContaining({ id: holding.id })]);

      await s.service();
      // The example seed holds expiring qualifications of other organizations,
      // so the count is the test's one plus whatever the seed adds.
      const notified = await qualifications.notifyExpiring().orThrow();

      expect(notified).toBeGreaterThanOrEqual(1);
      expect(await qualifications.notifyExpiring().orThrow()).toBe(0);

      await s.as(owner);

      const revoked = await qualifications
        .revoke({ qualificationId: holding.id, reason: "Failed the check" })
        .orThrow();

      expect(revoked).toMatchObject({
        status: "revoked",
        revokeReason: "Failed the check",
      });
      expect(
        await qualifications
          .gaps({ organizationId: org, status: "missing" })
          .orThrow(),
      ).toHaveLength(1);

      await s.asRole(outsider);

      expect(
        (await qualifications.typePage({ organizationId: org }).orThrow())
          .items,
      ).toEqual([]);

      await s.service();

      const events = await s.rows<{ type: string }>(
        "select type from better_supabase.outbox_events where tenant_id = $1 and type like 'qualification%'",
        [org],
      );

      expect(new Set(events.map((row) => row.type))).toEqual(
        new Set([
          "qualification_type.created",
          "qualification.granted",
          "qualification.expiry_warned",
          "qualification.revoked",
        ]),
      );
    } finally {
      await s.close();
    }
  });

  it("checks employees without an account against a record's levelled requirements", async () => {
    const s = await BlockSession.open(pool);
    const schema = "q_employee_it";

    try {
      await s.rows(
        `create table public.bsb_q_jobs (
           id uuid primary key default gen_random_uuid(),
           organization_id uuid not null,
           name text not null
         )`,
      );
      await s.rows("grant select on public.bsb_q_jobs to authenticated");
      await s.install(
        ["organizations", "outbox", "employees", "subjects", "qualifications"],
        {
          subjects: {
            job: { table: "public.bsb_q_jobs", idType: "uuid", title: "name" },
          },
          modules: {
            employees: { schema },
            qualifications: {
              schema,
              options: {
                holderTypes: ["member", "employee"],
                levels: true,
                records: true,
              },
            },
          },
        },
      );

      const owner = await s.user("owner");
      const ada = await s.user("ada");
      const org = await s.organization(owner, { member: ada });
      await s.service();
      const adaEmployee = await s.value<string>("gen_random_uuid()");
      const crew = await s.value<string>("gen_random_uuid()");
      const novice = await s.value<string>("gen_random_uuid()");
      await s.client.query(
        `insert into ${schema}.employees (id, tenant_id, user_id, name, job_title) values ($1, $2, $3, 'Ada', 'Welder'), ($4, $2, null, 'Crew', 'Welder'), ($5, $2, null, 'Novice', 'Welder')`,
        [adaEmployee, org, ada.id, crew, novice],
      );

      const [created] = await s.rows<{ id: string }>(
        "insert into public.bsb_q_jobs (organization_id, name) values ($1, 'Weld the frame') returning id",
        [org],
      );

      const job = created?.id ?? "";

      const qualifications = createQualifications({
        transport: sqlTransport(s.sql),
        schema,
      });

      await s.as(owner);

      const welding = await qualifications
        .saveType({
          organizationId: org,
          input: {
            key: "welding",
            name: "Welding",
            holderTypes: ["employee"],
            validForMonths: 24,
          },
        })
        .orThrow();

      expect(
        await qualifications
          .requireForRecord({
            typeId: welding.id,
            subjectType: "job",
            subjectId: crypto.randomUUID(),
          })
          .then(hint),
      ).toBe("QUALIFICATION_REQUIREMENT_INVALID");

      const requirement = await qualifications
        .requireForRecord({
          typeId: welding.id,
          subjectType: "job",
          subjectId: job,
          minLevel: 3,
        })
        .orThrow();

      expect(requirement).toMatchObject({
        targetType: "record",
        targetValue: `job:${job}`,
        minLevel: 3,
      });

      await qualifications
        .addRequirement({
          typeId: welding.id,
          targetType: "job_title",
          targetValue: "welder",
        })
        .orThrow();

      const crewHolding = await qualifications
        .grant({
          organizationId: org,
          input: {
            typeKey: "welding",
            holderType: "employee",
            holderId: crew,
            level: 4,
          },
        })
        .orThrow();

      expect(crewHolding).toMatchObject({ holderId: crew, level: 4 });

      await qualifications
        .grant({
          organizationId: org,
          input: {
            typeKey: "welding",
            holderType: "employee",
            holderId: novice,
            level: 1,
          },
        })
        .orThrow();

      expect(
        await qualifications
          .grant({
            organizationId: org,
            input: {
              typeKey: "welding",
              holderType: "employee",
              holderId: crypto.randomUUID(),
            },
          })
          .then(hint),
      ).toBe("QUALIFICATION_HOLDER_INVALID");
      expect(
        await qualifications
          .grant({
            organizationId: org,
            input: {
              typeKey: "welding",
              holderType: "employee",
              holderId: novice,
              level: 9,
            },
          })
          .then(hint),
      ).toBe("QUALIFICATION_INVALID");

      const checked = await qualifications
        .checkRecord({
          organizationId: org,
          subjectType: "job",
          subjectId: job,
          holderType: "employee",
          holderIds: [crew, novice, adaEmployee],
        })
        .orThrow();

      expect(checked).toEqual([
        { holderId: crew, qualified: true, missing: [] },
        {
          holderId: novice,
          qualified: false,
          missing: [
            expect.objectContaining({
              typeKey: "welding",
              status: "below_level",
              requiredLevel: 3,
              level: 1,
            }),
          ],
        },
        {
          holderId: adaEmployee,
          qualified: false,
          missing: [expect.objectContaining({ status: "missing" })],
        },
      ]);

      // Two years on, the crew's holding has expired.
      expect(
        (
          await qualifications
            .checkRecord({
              organizationId: org,
              subjectType: "job",
              subjectId: job,
              holderType: "employee",
              holderIds: [crew],
              on: today().add({ years: 3 }),
            })
            .orThrow()
        )[0]?.missing,
      ).toEqual([expect.objectContaining({ status: "expired" })]);

      // The job title requirement reaches employees without an account.
      expect(
        await qualifications
          .gaps({ organizationId: org, holderType: "employee" })
          .orThrow(),
      ).toEqual([
        expect.objectContaining({
          holderId: adaEmployee,
          holderTitle: "Ada",
          status: "missing",
        }),
      ]);

      // Ada reads her own holdings and gaps through her employee row.
      await qualifications
        .grant({
          organizationId: org,
          input: {
            typeKey: "welding",
            holderType: "employee",
            holderId: adaEmployee,
            level: 3,
          },
        })
        .orThrow();
      await s.asRole(ada);

      expect(
        await qualifications
          .of({ holderType: "employee", holderId: adaEmployee })
          .orThrow(),
      ).toEqual([expect.objectContaining({ level: 3 })]);
      expect(
        await qualifications
          .of({ holderType: "employee", holderId: crew })
          .orThrow(),
      ).toEqual([]);
    } finally {
      await s.close();
    }
  });
});
