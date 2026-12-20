import { Pool } from "pg";
import { afterAll, describe, expect, it } from "vitest";

import {
  createEnrollments,
  sqlTransport,
} from "../../src/blocks/enrollments/index.ts";
import { BlockSession, dbUrl, reachable } from "./block-session.ts";

const live = await reachable();

describe.skipIf(!live)("enrollments", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 2 });

  afterAll(() => pool.end());

  it("enrolls subjects in a program and tracks their steps", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.install(["organizations", "outbox", "audit", "enrollments"]);
      const owner = await s.user("owner");
      const member = await s.user("member");
      const outsider = await s.user("outsider");
      const tenant = await s.organization(owner, { member });

      await s.as(owner);

      const enrollments = createEnrollments({
        transport: sqlTransport(s.sql),
        tenant,
      });

      const program = await enrollments
        .saveProgram({
          key: "customer-setup",
          name: "Customer setup",
          subjectTypes: ["customer"],
          steps: [{ id: "kickoff", title: "Kickoff" }, { id: "import" }],
        })
        .orThrow();

      expect(program.version).toBe(1);

      const customer = { type: "customer", id: "c1" };

      const enrolled = await enrollments
        .enroll({ program: "customer-setup", subject: customer })
        .orThrow();

      expect(enrolled).toMatchObject({
        subject: customer,
        status: "active",
        programVersion: 1,
        totalSteps: 2,
      });

      expect(
        (
          await enrollments
            .complete({ enrollmentId: enrolled.id, step: "kickoff" })
            .orThrow()
        ).completedSteps,
      ).toBe(1);

      const completed = await enrollments
        .complete({ enrollmentId: enrolled.id, step: "import" })
        .orThrow();

      expect(completed.status).toBe("completed");
      expect(completed.progress.map((step) => step.step)).toEqual([
        "kickoff",
        "import",
      ]);

      const changed = await enrollments
        .saveProgram({
          id: program.id,
          version: 1,
          steps: [{ id: "kickoff" }, { id: "import" }, { id: "train" }],
        })
        .orThrow();

      expect(changed.version).toBe(2);
      expect(
        await s.hint("better_supabase.upsert_enrollment_program($1, $2)", [
          tenant,
          { id: program.id, version: 1, name: "Stale" },
        ]),
      ).toBe("ENROLLMENTS_PROGRAM_CONFLICT");

      const reenrolled = await enrollments
        .enroll({ program: "customer-setup", subject: customer })
        .orThrow();

      expect(reenrolled).toMatchObject({
        id: enrolled.id,
        status: "active",
        programVersion: 2,
        completedSteps: 2,
        totalSteps: 3,
      });

      await s.as(member);

      const asMember = createEnrollments({
        transport: sqlTransport(s.sql),
        tenant,
      });

      expect(
        await asMember.list({ program: "customer-setup" }).orThrow(),
      ).toHaveLength(1);
      expect(
        await s.hint("better_supabase.cancel_enrollment($1)", [enrolled.id]),
      ).toBe("ENROLLMENTS_FORBIDDEN");

      await s.as(owner);

      const cancelled = await enrollments.cancel(enrolled.id).orThrow();

      expect(cancelled.status).toBe("cancelled");
      expect(
        await s.hint("better_supabase.complete_enrollment_step($1, $2)", [
          enrolled.id,
          "train",
        ]),
      ).toBe("ENROLLMENTS_INVALID");
      expect(
        (
          await enrollments
            .enroll({ program: "customer-setup", subject: customer })
            .orThrow()
        ).status,
      ).toBe("active");

      await s.as(outsider);

      expect(
        await s.hint("better_supabase.enroll($1, $2, $3, $4)", [
          tenant,
          "customer-setup",
          "customer",
          "c2",
        ]),
      ).toBe("ENROLLMENTS_FORBIDDEN");

      await s.service();

      expect(
        await s.rows<{ type: string }>(
          `select type from better_supabase.outbox_events
           where type like 'enrollment%' order by type`,
        ),
      ).toEqual(
        expect.arrayContaining([
          { type: "enrollment.created" },
          { type: "enrollment.step_completed" },
          { type: "enrollment.completed" },
          { type: "enrollment.cancelled" },
        ]),
      );

      await s.as(owner);
      const archived = await enrollments.archiveProgram(program.id).orThrow();

      expect(archived.archivedAt).toBeDefined();
      expect(
        (await enrollments.programs().orThrow()).map((row) => row.id),
      ).not.toContain(program.id);
      expect(
        (await enrollments.programs({ includeArchived: true }).orThrow()).map(
          (row) => row.id,
        ),
      ).toContain(program.id);

      const refused = await enrollments.enroll({
        program: program.key,
        subject: { type: "user", id: owner.id },
      });

      expect(refused.ok).toBe(false);
      expect(
        (await enrollments.restoreProgram(program.id).orThrow()).archivedAt,
      ).toBeUndefined();

      const early = await enrollments.purgeProgram(program.id);

      expect(early.ok).toBe(false);
      expect(early.error?.code).toBe("55000");

      await enrollments.archiveProgram(program.id).orThrow();

      expect(await enrollments.purgeProgram(program.id).orThrow()).toBe(true);
    } finally {
      await s.close();
    }
  });
});
