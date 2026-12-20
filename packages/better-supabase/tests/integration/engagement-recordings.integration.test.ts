import { Pool } from "pg";
import { afterAll, describe, expect, it } from "vitest";

import type {
  NoteTaker,
  Transcriber,
} from "../../src/blocks/activities/index.ts";
import type { AiFiles } from "../../src/blocks/ai-files/types.ts";
import type { Result } from "../../src/core/result.ts";
import type { BlockSqlLayout } from "../../src/sql/module-types.ts";

import { createActivities } from "../../src/blocks/activities/index.ts";
import { createContacts } from "../../src/blocks/contacts/index.ts";
import { withBlockSubjects } from "../../src/config/block-subjects.ts";
import { sqlTransport } from "../../src/core/block-transport.ts";
import { AsyncResult } from "../../src/core/result.ts";
import { BlockSession, dbUrl, reachable } from "./block-session.ts";

const live = await reachable();

const layout: BlockSqlLayout = {
  subjects: withBlockSubjects({}, ["contacts"], {}),
  modules: { activities: { options: { recordings: true } } },
};

const MODULES = [
  "organizations",
  "outbox",
  "subjects",
  "contacts",
  "ai-files",
  "tasks",
  "activities",
];

const hint = (result: Result<unknown>): string =>
  result.ok ? "ok" : (result.error.hint ?? result.error.message);

// SAFETY: the activities block only signs and reads files.
const files = {
  files: {
    sign: (file: string) => AsyncResult.ok(`https://files.test/${file}`),
    read: (file: string) =>
      AsyncResult.ok({ file: { id: file }, data: new Uint8Array(3) }),
  },
} as unknown as AiFiles;

const transcriber: Transcriber = {
  apiVersion: 1,
  model: "stt-test",
  transcribe: async (input) => ({
    language: input.language ?? "en",
    durationSeconds: (await input.read()).length,
    segments: [
      { speaker: "Rep", startMs: 0, endMs: 3000, text: "Thanks for joining." },
      {
        speaker: "Buyer",
        startMs: 3000,
        endMs: 8000,
        text: "Send the proposal by Friday.",
        confidence: 0.82,
      },
    ],
  }),
};

const noteTaker: NoteTaker = {
  apiVersion: 1,
  model: "notes-test",
  summarize: async (input) => ({
    summary: `${input.transcript.length} turns: ${input.transcript
      .map((segment) => segment.text)
      .join(" ")}`,
    actionItems: [{ text: "Send the proposal" }],
  }),
};

describe.skipIf(!live)("activity recordings", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 2 });

  afterAll(() => pool.end());

  it("transcribes recordings and writes notes for teammates to read", async () => {
    const s = await BlockSession.open(pool);

    try {
      const owner = await s.user("owner");
      const rep = await s.user("rep");
      const stranger = await s.user("stranger");
      await s.install(MODULES, layout);
      const org = await s.organization(owner, { member: rep });
      await s.organization(stranger);
      const transport = sqlTransport(s.sql);

      const activities = createActivities({
        transport,
        files,
        transcriber,
        noteTaker,
      });

      await s.asRole(rep);

      const acme = await createContacts({ transport })
        .saveCompany({ organizationId: org, input: { name: "Acme" } })
        .orThrow();

      const call = await activities
        .log({
          organizationId: org,
          input: { type: "call", title: "Discovery call" },
          subjects: [{ type: "company", id: acme.id }],
        })
        .orThrow();

      await s.service();

      const file = async (userId: string, status = "ready") => {
        const [row] = await s.rows<{ id: string }>(
          `insert into better_supabase.ai_files (tenant_id, owner_id, bucket, filename, media_type, byte_size, status)
           values ($1, $2, 'ai-files', 'call.webm', 'audio/webm', 3, $3) returning id`,
          [org, userId, status],
        );

        return row!.id;
      };

      const mine = await file(rep.id);
      const second = await file(rep.id);
      const pending = await file(rep.id, "pending");
      const owners = await file(owner.id);

      await s.asRole(rep);

      const told = Temporal.Now.instant();

      const recording = await activities
        .attachRecording({
          activityId: call.id,
          fileId: mine,
          language: "en",
          consentBasis: "consent",
          notifiedAt: told,
        })
        .orThrow();

      expect(recording).toMatchObject({
        activityId: call.id,
        fileId: mine,
        filename: "call.webm",
        mediaType: "audio/webm",
        status: "pending",
        language: "en",
        consentBasis: "consent",
        segmentCount: 0,
      });
      expect(
        hint(
          await activities.attachRecording({
            activityId: call.id,
            fileId: mine,
          }),
        ),
      ).toBe("ACTIVITY_RECORDING_EXISTS");
      expect(
        hint(
          await activities.attachRecording({
            activityId: call.id,
            fileId: pending,
          }),
        ),
      ).toBe("AI_FILE_NOT_FOUND");
      expect(
        hint(
          await activities.attachRecording({
            activityId: call.id,
            fileId: owners,
          }),
        ),
      ).toBe("AI_FILE_NOT_FOUND");

      const invalid = await activities.saveTranscript({
        recordingId: recording.id,
        transcript: { segments: [{ startMs: 5, endMs: 1, text: "backwards" }] },
      });

      expect(hint(invalid)).toBe("ACTIVITY_TRANSCRIPT_INVALID");

      await s.service();

      const transcribed = await activities
        .transcribe({ recordingId: recording.id })
        .orThrow();

      expect(transcribed).toMatchObject({
        status: "transcribed",
        model: "stt-test",
        durationSeconds: 3,
        segmentCount: 2,
      });
      expect(
        await s.value<boolean>(
          "better_supabase.fail_activity_recording($1, 'late')",
          [recording.id],
        ),
      ).toBe(false);

      await s.asRole(owner);

      const transcript = await activities
        .transcript({ recordingId: recording.id, limit: 1 })
        .orThrow();

      expect(transcript).toEqual([
        {
          position: 1,
          speaker: "Rep",
          startMs: 0,
          endMs: 3000,
          text: "Thanks for joining.",
        },
      ]);
      expect(
        await activities
          .transcript({ recordingId: recording.id, after: 1 })
          .orThrow(),
      ).toMatchObject([{ position: 2, confidence: 0.82 }]);

      await s.asRole(rep);

      const notes = await activities
        .summarize({ activityId: call.id })
        .orThrow();

      expect(notes).toMatchObject({
        source: "ai",
        model: "notes-test",
        summary: "2 turns: Thanks for joining. Send the proposal by Friday.",
      });
      expect(notes.actionTaskIds).toHaveLength(1);

      const edited = await activities
        .saveNotes({
          activityId: call.id,
          notes: { summary: "Proposal due Friday." },
        })
        .orThrow();

      expect(edited).toMatchObject({
        source: "member",
        actionTaskIds: expect.any(Array),
      });
      expect(edited.model).toBeUndefined();
      expect(
        hint(
          await activities.saveNotes({
            activityId: call.id,
            notes: { summary: "" },
          }),
        ),
      ).toBe("ACTIVITY_NOTES_INVALID");

      await s.asRole(stranger);

      expect(await activities.recordings(call.id).orThrow()).toEqual([]);
      expect(await activities.notes(call.id).orThrow()).toBeUndefined();
      expect(
        await activities.transcript({ recordingId: recording.id }).orThrow(),
      ).toEqual([]);
      expect(
        hint(
          await activities.attachRecording({
            activityId: call.id,
            fileId: mine,
          }),
        ),
      ).toBe("ACTIVITY_NOT_FOUND");
      expect(
        hint(
          await activities.saveNotes({
            activityId: call.id,
            notes: { summary: "x" },
          }),
        ),
      ).toBe("ACTIVITY_NOT_FOUND");

      await s.asRole(rep);

      const waiting = await activities
        .attachRecording({ activityId: call.id, fileId: second })
        .orThrow();

      await s.service();

      expect(await activities.drainRecordings().orThrow()).toBe(0);
      expect(
        hint(await activities.transcribe({ recordingId: waiting.id })),
      ).toBe("ACTIVITY_RECORDING_CONSENT_MISSING");

      await s.asRole(rep);
      await activities
        .setRecordingConsent({
          recordingId: waiting.id,
          consentBasis: "legitimate_interest",
          notifiedAt: told,
        })
        .orThrow();
      await s.service();

      expect(await activities.drainRecordings().orThrow()).toBe(1);
      expect(await activities.drainRecordings().orThrow()).toBe(0);
      expect(
        await s.value<string[]>(
          `(select array_agg(type order by type) from better_supabase.outbox_events
           where type like 'activity.%' and payload ->> 'activityId' = $1)`,
          [call.id],
        ),
      ).toEqual([
        "activity.logged",
        "activity.recorded",
        "activity.recorded",
        "activity.summarized",
        "activity.summarized",
        "activity.transcribed",
        "activity.transcribed",
      ]);

      await s.asRole(owner);
      const all = await activities.recordings(call.id).orThrow();

      expect(all.map((item) => item.status)).toEqual([
        "transcribed",
        "transcribed",
      ]);
      expect((await activities.notes(call.id).orThrow())?.summary).toBe(
        "Proposal due Friday.",
      );
    } finally {
      await s.close();
    }
  });
});
