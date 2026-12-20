import { describe, expect, it } from "vitest";

import { customContracts, renderBlocks } from "../../../src/sql/render.ts";
import { upgradePlan } from "../../../src/sql/upgrade.ts";

const sqlOf = (
  options: Record<string, unknown> = {},
  extra: readonly string[] = [],
): string =>
  renderBlocks(["activities", ...extra], {
    subjects: {
      deal: { table: "public.deals" },
      note: { table: "public.notes", tenant: false },
    },
    modules: { activities: { options } },
  })
    .filter((file) => file.module === "activities")
    .map((file) => file.contents)
    .join("\n");

describe("activities module", () => {
  it("checks every subject's tenant and readability", () => {
    const sql = sqlOf();

    expect(sql).toContain(
      `when 'deal' then exists (select 1 from "public"."deals" s where s."id" = better_supabase.try_column_type((v_item ->> 'id'), (null::"public"."deals")."id") and s."organization_id" = better_supabase.try_column_type(v_tenant::text, (null::"public"."deals")."organization_id"))`,
    );
    expect(sql).not.toContain(`when 'note' then`);
    expect(sql).toContain("'{call,email,meeting,note,task}'::text[]");
    expect(sql).not.toContain("activity.assigned");
  });

  it("notifies an assigned owner with notifications installed", () => {
    expect(sqlOf({}, ["notifications"])).toContain(
      "'type', 'activity.assigned'",
    );
  });

  it("takes configured types and rejects bad ones", () => {
    expect(sqlOf({ types: ["call", "visit"] })).toContain(
      "'{call,visit}'::text[]",
    );
    expect(() => sqlOf({ types: ["Visit"] })).toThrow(/lowercase names/);
  });
});

describe("activities module, layouts", () => {
  it("renders nothing in custom mode and refuses every subject without a registry", () => {
    expect(
      renderBlocks(["activities"], {
        modules: { activities: { mode: "custom" } },
      })
        .filter((file) => file.module === "activities")
        .map((file) => file.contents)
        .join(""),
    ).not.toContain("log_activity");

    const sql = renderBlocks(["activities"], {})
      .filter((file) => file.module === "activities")
      .map((file) => file.contents)
      .join("\n");

    expect(sql).toContain("if not false then");
  });
});

describe("activities module, recordings", () => {
  it("adds nothing by default", () => {
    const sql = sqlOf();

    expect(sql).not.toContain("activity_recordings");
    expect(sql).not.toContain("upsert_activity_notes");
  });

  it("stores recordings on ai-files with transcripts and notes", () => {
    const sql = sqlOf({ recordings: true });

    expect(sql).toContain(
      'create table "better_supabase"."activity_recordings"',
    );
    expect(sql).toContain('references "better_supabase"."ai_files"');
    expect(sql).toContain(
      'create table "better_supabase"."activity_transcript_segments"',
    );
    expect(sql).toContain('create table "better_supabase"."activity_notes"');
    expect(sql).toContain(
      'function "better_supabase"."attach_activity_recording"',
    );
    expect(sql).not.toContain("activities.transcribe:");
  });

  it("emits recording events with outbox installed", () => {
    const sql = sqlOf({ recordings: true }, ["outbox"]);

    expect(sql).toContain("'activity.recorded'");
    expect(sql).toContain("'activity.transcribed'");
    expect(sql).toContain("'activity.summarized'");
  });

  it("queues a transcription with jobs installed", () => {
    expect(sqlOf({ recordings: true }, ["queue"])).toContain(
      "'activities.transcribe:' || v_recording::text",
    );
  });

  it("gates transcription on a lawful basis and a notice time", () => {
    const sql = sqlOf({ recordings: true }, ["queue"]);

    expect(sql).toContain(
      `"consent_basis" text constraint "bsb_activity_recordings_consent_basis_check" check ("consent_basis" is null or "consent_basis" in ('consent', 'contract', 'legal_obligation', 'vital_interest', 'public_task', 'legitimate_interest'))`,
    );
    expect(sql).toContain('"notified_at" timestamptz');
    expect(sql).toContain(
      'function "better_supabase"."set_activity_recording_consent"',
    );
    expect(sql).toContain("hint = 'ACTIVITY_RECORDING_CONSENT_MISSING'");
    expect(sql).toMatch(/if v_ready then\s+perform/u);
    expect(sql).toContain(
      'and rx."consent_basis" is not null and rx."notified_at" is not null',
    );
  });

  it("adds the consent columns when upgrading from version 5, keeping null", () => {
    const step = (options: Record<string, unknown>) =>
      upgradePlan([{ module: "activities", version: 5 }], {
        modules: { activities: { options } },
      })[0]?.steps.find((each) => each.from === 5)?.sql;

    expect(step({ recordings: true })).toContain(
      'alter table if exists "better_supabase"."activity_recordings" add column if not exists "notified_at" timestamptz;',
    );
    expect(step({ recordings: true })).not.toContain("update ");
    expect(step({})).toBe("");
  });

  it("needs a managed ai-files block", () => {
    expect(() =>
      renderBlocks(["activities"], {
        modules: {
          activities: { options: { recordings: true } },
          "ai-files": { mode: "custom" },
        },
      }),
    ).toThrow(/ai-files/);
  });

  it("lists the recording functions in the contract only when on", () => {
    const names = (options: Record<string, unknown>) =>
      customContracts(["activities"], {
        modules: { activities: { mode: "custom", options } },
      })
        .find((contract) => contract.module === "activities")
        ?.functions.map((fn) => fn.name);

    expect(names({})).not.toContain("upsert_activity_notes");
    expect(names({ recordings: true })).toEqual(
      expect.arrayContaining([
        "attach_activity_recording",
        "upsert_activity_transcript",
        "upsert_activity_notes",
      ]),
    );
  });
});

describe("activities module, bookings", () => {
  const withBookings = (
    options: Record<string, unknown>,
    extra: readonly string[] = ["bookings"],
    bookings: Record<string, unknown> = {},
  ): string =>
    renderBlocks(["activities", ...extra], {
      modules: { activities: { options }, bookings },
    })
      .filter((file) => file.module === "activities")
      .map((file) => file.contents)
      .join("\n");

  it("logs no bookings unless the option is on", () => {
    expect(withBookings({})).not.toContain("bsb_booking_activity");
  });

  it("needs the bookings block and the meeting type", () => {
    expect(() => withBookings({ bookings: true }, [])).toThrow(
      /needs the bookings block/,
    );
    expect(() =>
      withBookings({ bookings: true, types: ["call", "note"] }),
    ).toThrow(/needs "meeting"/);
  });

  it("keeps a meeting per confirmed booking, without parties", () => {
    const sql = withBookings({ bookings: true }, ["bookings", "outbox"]);

    expect(sql).toContain(
      'after insert or update of "status", "during" on "better_supabase"."bookings"',
    );
    expect(sql).toContain("v_ref text := 'booking:' || new.\"id\"::text;");
    expect(sql).toContain('v_owner uuid := new."created_by";');
    expect(sql).toContain(
      "'meeting', coalesce(v_title, 'Booking'), new.\"notes\"",
    );
    expect(sql).toContain("activity.completed");
    expect(sql).not.toContain('"company_people"');
  });

  it("links the booker's person and company with parties installed", () => {
    const sql = withBookings({ bookings: true }, ["bookings", "contacts"]);

    expect(sql).toContain('from "better_supabase"."people" p');
    expect(sql).toContain(
      "values (v_tenant, v_id, 'person', v_person::text, 1)",
    );
    expect(sql).toContain(
      "select v_tenant, v_id, 'company', c.\"id\"::text, 2",
    );
  });

  it("falls back when bookings has no notes or author column", () => {
    const sql = renderBlocks(["activities", "bookings"], {
      modules: {
        activities: { options: { bookings: true } },
        bookings: {
          tables: { bookings: "public.bookings" },
          columns: { bookings: { notes: null, createdBy: null } },
        },
      },
      ownTables: { "public.bookings": "supabase/schemas/bookings.sql" },
    })
      .filter((file) => file.module === "activities")
      .map((file) => file.contents)
      .join("\n");

    expect(sql).toContain("v_owner uuid := null::uuid;");
    expect(sql).toContain("coalesce(v_title, 'Booking'), null::text");
  });
});
