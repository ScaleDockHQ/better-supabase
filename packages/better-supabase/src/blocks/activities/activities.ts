import type { BlockFields, FieldsOf } from "../../core/block-fields.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type { ErrorMapper } from "../../core/errors.ts";
import type { Logger } from "../../core/logger.ts";
import type { StandardSchemaV1 } from "../../core/standard.ts";
import type { AiFiles } from "../ai-files/types.ts";
import type { JobHandler } from "../queue/types.ts";
import type { BlockTemporalOptions } from "../shared.ts";
import type {
  ActivityNotes,
  ActivityNotesInput,
  ActivityRecording,
  NoteTaker,
  RecordingConsentBasis,
  Transcriber,
  Transcript,
  TranscriptSegment,
} from "./recordings.ts";

import { blockFields } from "../../core/block-fields.ts";
import { injectableOf } from "../../core/block-helpers.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import { DbException, dbError } from "../../core/errors.ts";
import { AsyncResult, err, ok } from "../../core/result.ts";
import {
  applyTemporal,
  blockCall,
  errorText,
  instantArg,
  isRecord,
  optionalInstant,
  optionalText,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";
import {
  notesArg,
  notesOf,
  recordingOf,
  segmentOf,
  segmentsArg,
  transcriptOf,
} from "./recordings.ts";

/** A record an activity is on. */
export interface ActivitySubject {
  readonly type: string;
  readonly id: string;
}

/**
 * Who reads an activity besides its author and owner: the tenant's readers of
 * its records (`team`), also guests with a read grant on one of them
 * (`subject`), or only members with one of `restrictedRoles` on a record's team
 * or `activities.read_restricted` (`restricted`).
 */
export type ActivityAudience = "team" | "subject" | "restricted";

const AUDIENCES: ReadonlySet<unknown> = new Set([
  "team",
  "subject",
  "restricted",
]);

const isAudience = (value: unknown): value is ActivityAudience =>
  AUDIENCES.has(value);

/** A call, email, meeting, note or task logged on one or more records. */
export interface Activity<F extends object = Record<never, never>> {
  readonly id: string;
  readonly organizationId: string;
  /** `call`, `email`, `meeting`, `note`, `task` or a configured type. */
  readonly type: string;
  readonly title: string;
  readonly body?: string;
  /** How it went, such as `connected`, `no_answer` or `replied`. */
  readonly outcome?: string;
  readonly ownerId?: string;
  readonly dueAt?: Temporal.Instant;
  readonly doneAt?: Temporal.Instant;
  readonly durationSeconds?: number;
  /** The id in the system it came from, such as a mail or calendar provider. */
  readonly externalRef?: string;
  /** The records it is on; the first is its main record. */
  readonly subjects: readonly ActivitySubject[];
  /** Open and past its due time. */
  readonly overdue: boolean;
  readonly createdBy?: string;
  readonly createdAt: Temporal.Instant;
  /** Set while the activity is archived. */
  readonly archivedAt?: Temporal.Instant;
  /** `team` unless set; absent when the table has no audience column. */
  readonly audience?: ActivityAudience;
  /** The record team roles that read a `restricted` activity. */
  readonly restrictedRoles?: readonly string[];
  /** One of `options.noteCategories`. */
  readonly category?: string;
  /** When it locks: after this, only an addendum or an error flag changes it. */
  readonly lockedAt?: Temporal.Instant;
  /** The activity this one is an addendum to. */
  readonly amendsId?: string;
  /** A care plan goal it reports on. */
  readonly goalId?: string;
  /** When it was flagged as entered in error, by whom and why. */
  readonly markedErrorAt?: Temporal.Instant;
  readonly markedErrorBy?: string;
  readonly markedErrorReason?: string;
  /**
   * The app's extra columns (the columns the app's schema files add), by column
   * name.
   */
  readonly fields: Readonly<Record<string, unknown>> & F;
}

/**
 * The fields of a write. On update, left out keeps the value and `null` clears
 * it.
 */
export interface ActivityInput<F extends object = Record<never, never>> {
  readonly type?: string;
  readonly title?: string;
  readonly body?: string | null;
  readonly outcome?: string | null;
  /** Defaults to the caller on `log`. */
  readonly ownerId?: string | null;
  readonly dueAt?: Temporal.Instant | null;
  readonly doneAt?: Temporal.Instant | null;
  readonly durationSeconds?: number | null;
  /** Logging the same `externalRef` again updates the activity. */
  readonly externalRef?: string | null;
  /** `null` sets it back to `team`. */
  readonly audience?: ActivityAudience | null;
  /** An empty list clears the roles. */
  readonly restrictedRoles?: readonly string[];
  readonly category?: string | null;
  readonly goalId?: string | null;
  /** Values for the extra columns, by column name. */
  readonly fields?: Partial<F> & Readonly<Record<string, unknown>>;
}

/** `F` types the activities' extra columns, from the `fields` schema. */
export interface Activities<F extends object = Record<never, never>> {
  /**
   * Logs an activity on the records in `subjects`, the first being its main
   * record.
   */
  log(input: {
    organizationId: string;
    input: ActivityInput<F> & { readonly type: string; readonly title: string };
    subjects: readonly ActivitySubject[];
  }): AsyncResult<Activity<F>>;
  /** Changes an activity, and its records when `subjects` is given. */
  update(input: {
    id: string;
    input: ActivityInput<F>;
    subjects?: readonly ActivitySubject[] | undefined;
  }): AsyncResult<Activity<F>>;
  /** Marks it done now, with an outcome, or open again with `done: false`. */
  complete(
    input: { id: string } & {
      readonly done?: boolean;
      readonly outcome?: string;
    },
  ): AsyncResult<Activity<F>>;
  /**
   * Archives an activity: it leaves `of`, `next`, `open` and search, and takes
   * no changes until it is restored. A locked note refuses it. Records
   * `activity.archived`.
   */
  archive(id: string): AsyncResult<Activity<F>>;
  /** Brings an archived activity back; records `activity.restored`. */
  restore(id: string): AsyncResult<Activity<F>>;
  /**
   * Removes an activity for good, with its records, recordings and notes.
   * `permissions.purge` gates this; without it whoever may edit it may.
   * Resolves with `false` when there was nothing to purge.
   */
  purge(id: string): AsyncResult<boolean>;
  /**
   * Adds an addendum to an activity the caller can read: a new activity with
   * `body`, on the same records, with the same type, title and audience. A
   * locked note changes this way only.
   */
  amend(input: { id: string; body: string }): AsyncResult<Activity<F>>;
  /**
   * Flags an activity as entered in error with a reason. The row stays and
   * locks. The author, the owner and members with `activities.manage` may.
   */
  markError(input: { id: string; reason: string }): AsyncResult<Activity<F>>;
  /** A record's activities, newest first (50 by default, at most 200). */
  of(
    input: { subject: ActivitySubject } & {
      readonly types?: readonly string[];
      readonly before?: Temporal.Instant;
      /**
       * The previous page's last id, with `before`, so activities that share
       * its time are neither skipped nor repeated.
       */
      readonly beforeId?: string;
      readonly limit?: number;
      /** `true` lists only the archived ones; they are hidden otherwise. */
      readonly archived?: boolean;
    },
  ): AsyncResult<Activity<F>[]>;
  /** The next open activity with a due time on a record, or `undefined`. */
  next(subject: ActivitySubject): AsyncResult<Activity<F> | undefined>;
  /** A member's open activities, earliest due first. Default: the caller's. */
  open(
    input: { organizationId: string } & {
      readonly ownerId?: string;
      readonly dueBefore?: Temporal.Instant;
      readonly limit?: number;
    },
  ): AsyncResult<Activity<F>[]>;
  /**
   * Attaches a ready ai-files file as a call or meeting recording
   * (`options.recordings`). With `consentBasis` and `notifiedAt` set and the
   * jobs block installed it queues a transcription on `activities.transcribe`;
   * without them the recording waits until `setRecordingConsent`.
   */
  attachRecording(
    input: { activityId: string; fileId: string } & {
      readonly language?: string;
      /** The GDPR Art. 6(1) lawful basis for processing the recording. */
      readonly consentBasis?: RecordingConsentBasis;
      /** When the people on the recording were told about it. */
      readonly notifiedAt?: Temporal.Instant;
    },
  ): AsyncResult<ActivityRecording>;
  /**
   * Records the lawful basis for processing a recording and when the people on
   * it were told. A pending recording can be transcribed from then on, and with
   * the jobs block its transcription is queued.
   */
  setRecordingConsent(input: {
    recordingId: string;
    consentBasis: RecordingConsentBasis;
    notifiedAt: Temporal.Instant;
  }): AsyncResult<ActivityRecording>;
  /** An activity's recordings, oldest first. */
  recordings(activityId: string): AsyncResult<ActivityRecording[]>;
  /** A recording's speaker turns in order (500 by default, at most 5000). */
  transcript(
    input: { recordingId: string } & {
      readonly after?: number;
      readonly limit?: number;
    },
  ): AsyncResult<TranscriptSegment[]>;
  /** Replaces a recording's transcript, from a transcriber or an import. */
  saveTranscript(input: {
    recordingId: string;
    transcript: Transcript & { readonly model?: string };
  }): AsyncResult<ActivityRecording>;
  /**
   * Transcribes a recording with `transcriber`, reading the file through
   * `files`, and saves the result. Runs on `service` when given.
   */
  transcribe(
    input: { recordingId: string } & { readonly signal?: AbortSignal },
  ): AsyncResult<ActivityRecording>;
  /**
   * The handler for the `activities.transcribe` queue. The last attempt marks
   * the recording failed with the error.
   */
  transcribeJob(): JobHandler<{ readonly recordingId: string }>;
  /**
   * Transcribes pending recordings without a queue (service role). Returns how
   * many succeeded; a failure marks its recording failed.
   */
  drainRecordings(options?: {
    readonly batch?: number;
    readonly signal?: AbortSignal;
  }): AsyncResult<number>;
  /** The activity's notes, or `undefined`. */
  notes(activityId: string): AsyncResult<ActivityNotes | undefined>;
  /** Saves notes a member wrote, replacing earlier ones. */
  saveNotes(input: {
    activityId: string;
    notes: ActivityNotesInput;
  }): AsyncResult<ActivityNotes>;
  /**
   * Writes the activity's notes with `noteTaker` from its transcripts and saves
   * them.
   */
  summarize(
    input: { activityId: string } & { readonly signal?: AbortSignal },
  ): AsyncResult<ActivityNotes>;
}

export interface ActivitiesOptions<
  S extends StandardSchemaV1 | undefined = undefined,
> extends BlockTemporalOptions {
  readonly transport: BlockTransport;
  /**
   * The module schema, or its API schema: `defineBlocks` passes it from
   * `blocks.generated.ts`.
   */
  readonly schema?: string;
  /**
   * A Standard Schema for the activities' extra columns (columns the app's
   * schema files add to the table), keyed by column name. It types and parses
   * `fields` on reads and validates them on writes.
   */
  readonly fields?: S;
  readonly hooks?: NoInfer<BlockHooks<Activities<FieldsOf<S>>>>;
  readonly logger?: Logger;
  readonly mappers?: readonly ErrorMapper[];
  /** Calls as the service role, for `transcribe`, its job and the drain. */
  readonly service?: BlockTransport;
  /** The ai-files block, which `transcribe` reads recordings through. */
  readonly files?: AiFiles;
  /** Turns recordings into transcripts, for `transcribe`. */
  readonly transcriber?: Transcriber;
  /** Writes notes from transcripts, for `summarize`. */
  readonly noteTaker?: NoteTaker;
}

const missing = <T>(what: string, hint: string): AsyncResult<T> =>
  AsyncResult.err(
    dbError("invalid_request", `createActivities has no ${what}`, { hint }),
  );

/** Runs a transcriber or note taker, its throw as an `unexpected` error. */
const provider = <T>(hint: string, run: () => Promise<T>): AsyncResult<T> =>
  AsyncResult.from(async () => {
    try {
      return ok(await run());
    } catch (cause) {
      return err(dbError("unexpected", errorText(cause), { hint }));
    }
  });

function activityOf(value: unknown): Activity {
  const row = recordOf(value, "activity");

  const optional = {
    body: optionalText(row["body"]),
    outcome: optionalText(row["outcome"]),
    ownerId: optionalText(row["owner_id"]),
    dueAt: optionalInstant(row["due_at"]),
    doneAt: optionalInstant(row["done_at"]),
    durationSeconds:
      typeof row["duration_seconds"] === "number"
        ? row["duration_seconds"]
        : undefined,
    externalRef: optionalText(row["external_ref"]),
    createdBy: optionalText(row["created_by"]),
    archivedAt: optionalInstant(row["archived_at"]),
    audience: isAudience(row["audience"]) ? row["audience"] : undefined,
    restrictedRoles: Array.isArray(row["restricted_roles"])
      ? row["restricted_roles"].map(textOf)
      : undefined,
    category: optionalText(row["category"]),
    lockedAt: optionalInstant(row["locked_at"]),
    amendsId: optionalText(row["amends_id"]),
    goalId: optionalText(row["goal_id"]),
    markedErrorAt: optionalInstant(row["marked_error_at"]),
    markedErrorBy: optionalText(row["marked_error_by"]),
    markedErrorReason: optionalText(row["marked_error_reason"]),
  };

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["tenant_id"]),
    type: textOf(row["type"]),
    title: textOf(row["title"]),
    subjects: recordsOf(row["subjects"], "activity subjects").map(
      (subject) => ({
        type: textOf(subject["type"]),
        id: textOf(subject["id"]),
      }),
    ),
    overdue: row["overdue"] === true,
    createdAt: requiredInstant(row["created_at"], "createdAt"),
    fields: isRecord(row["fields"]) ? row["fields"] : {},
    ...Object.fromEntries(
      Object.entries(optional).filter(([, value]) => value !== undefined),
    ),
  };
}

/** The attrs of a write: the keys the input sets, instants as ISO text. */
function attrsOf(input: ActivityInput): Record<string, unknown> {
  const { dueAt, doneAt, ...rest } = input;

  return {
    ...rest,
    ...(dueAt === undefined ? {} : { dueAt: instantArg(dueAt) ?? null }),
    ...(doneAt === undefined ? {} : { doneAt: instantArg(doneAt) ?? null }),
  };
}

const subjectsArg = (
  subjects: readonly ActivitySubject[],
): { type: string; id: string }[] =>
  subjects.map((subject) => ({ type: subject.type, id: subject.id }));

/**
 * The activities block: calls, emails, meetings, notes and tasks on any record
 * registered in `config.recordTypes`, for a record's activity panel, a "next
 * step" and a member's task list.
 */
export function createActivities<
  S extends StandardSchemaV1 | undefined = undefined,
>(options: ActivitiesOptions<S>): Activities<FieldsOf<S>> {
  type F = FieldsOf<S>;

  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);

  const service = blockCall(
    options.service ?? options.transport,
    options.schema,
    options.mappers,
  );

  const transcriber = injectableOf("transcriber", options.transcriber);
  const noteTaker = injectableOf("note taker", options.noteTaker);

  const fields: BlockFields<F> = blockFields(options.fields, "activity fields");

  const parsed = (activity: Activity): AsyncResult<Activity<F>> =>
    AsyncResult.from(() => fields.read(activity.fields)).map((value) => ({
      ...activity,
      fields: value,
    }));

  const parsedAll = (
    activities: readonly Activity[],
  ): AsyncResult<Activity<F>[]> =>
    AsyncResult.from(async () => {
      const out: Activity<F>[] = [];

      for (const activity of activities) {
        const read = await parsed(activity);

        if (!read.ok) {
          return read;
        }

        out.push(read.data);
      }

      return ok(out);
    });

  /** The attrs of a write, with the extra fields checked first. */
  const checked = (
    input: ActivityInput<F>,
  ): AsyncResult<Record<string, unknown>> => {
    const { fields: extra, ...rest } = input;

    if (extra === undefined) {
      return AsyncResult.ok(attrsOf(rest));
    }

    return AsyncResult.from(() => fields.write({ ...extra })).map((valid) => ({
      ...attrsOf(rest),
      fields: valid,
    }));
  };

  const saveTranscript: Activities<F>["saveTranscript"] = ({
    recordingId,
    transcript,
  }) =>
    service(
      "upsert_activity_transcript",
      {
        recording: recordingId,
        segments: segmentsArg(transcript.segments),
        attrs: {
          language: transcript.language ?? null,
          durationSeconds: transcript.durationSeconds ?? null,
          model: transcript.model ?? null,
        },
      },
      recordingOf,
    );

  const transcribe: Activities<F>["transcribe"] = ({
    recordingId,
    ...transcribeOptions
  }) => {
    const { files } = options;

    if (transcriber === undefined) {
      return missing("transcriber", "ACTIVITY_NO_TRANSCRIBER");
    }

    if (files === undefined) {
      return missing("files block", "ACTIVITY_NO_FILES");
    }

    return service(
      "get_activity_recording",
      { recording: recordingId },
      (value) => (value === null ? undefined : recordingOf(value)),
    )
      .andThen((recording) =>
        recording === undefined
          ? AsyncResult.err(
              dbError("not_found", "no such recording", {
                hint: "ACTIVITY_RECORDING_NOT_FOUND",
              }),
            )
          : recording.consentBasis === undefined ||
              recording.notifiedAt === undefined
            ? AsyncResult.err(
                dbError(
                  "conflict",
                  "record the recording's consent basis and notice time before it is transcribed",
                  { hint: "ACTIVITY_RECORDING_CONSENT_MISSING" },
                ),
              )
            : files.files
                .sign(recording.fileId)
                .map((url) => ({ recording, url })),
      )
      .andThen(({ recording, url }) =>
        provider("ACTIVITY_TRANSCRIBE_FAILED", () =>
          transcriber.transcribe(
            {
              file: {
                id: recording.fileId,
                filename: recording.filename,
                mediaType: recording.mediaType,
              },
              url,
              read: () =>
                files.files
                  .read(recording.fileId)
                  .map(({ data }) => data)
                  .orThrow(),
              ...(recording.language === undefined
                ? {}
                : { language: recording.language }),
            },
            transcribeOptions.signal === undefined
              ? {}
              : { signal: transcribeOptions.signal },
          ),
        ),
      )
      .andThen((transcript) =>
        saveTranscript({
          recordingId,
          transcript: { ...transcript, model: transcriber.model },
        }),
      );
  };

  const fail = (recordingId: string, error: string) =>
    service(
      "fail_activity_recording",
      { recording: recordingId, error },
      (value) => value === true,
    );

  const client: Activities<F> = {
    log: ({ organizationId, input, subjects }) =>
      checked(input)
        .andThen((attrs) =>
          call(
            "log_activity",
            { tenant: organizationId, attrs, subjects: subjectsArg(subjects) },
            activityOf,
          ),
        )
        .andThen(parsed),
    update: ({ id, input, subjects }) =>
      checked(input)
        .andThen((attrs) =>
          call(
            "update_activity",
            {
              activity: id,
              attrs,
              subjects: subjects === undefined ? null : subjectsArg(subjects),
            },
            activityOf,
          ),
        )
        .andThen(parsed),
    complete: ({ id, ...complete }) =>
      call(
        "complete_activity",
        {
          activity: id,
          done: complete.done ?? true,
          outcome: complete.outcome ?? null,
        },
        activityOf,
      ).andThen(parsed),
    archive: (id) =>
      call("archive_activity", { activity: id }, activityOf).andThen(parsed),
    restore: (id) =>
      call("restore_activity", { activity: id }, activityOf).andThen(parsed),
    purge: (id) =>
      call("purge_activity", { activity: id }, (value) => value === true),
    amend: ({ id, body }) =>
      call("amend_activity", { activity: id, body }, activityOf).andThen(
        parsed,
      ),
    markError: ({ id, reason }) =>
      call("mark_activity_error", { activity: id, reason }, activityOf).andThen(
        parsed,
      ),
    of: ({ subject, ...list }) =>
      call(
        "activities_of",
        {
          subject_type: subject.type,
          subject_id: subject.id,
          types: list.types === undefined ? null : [...list.types],
          before: instantArg(list.before) ?? null,
          page_size: list.limit ?? null,
          archived: list.archived ?? false,
          before_id: list.beforeId ?? null,
        },
        (value) => recordsOf(value, "activities_of").map(activityOf),
      ).andThen(parsedAll),
    next: (subject) =>
      call(
        "next_activity",
        { subject_type: subject.type, subject_id: subject.id },
        (value) => (value === null ? undefined : activityOf(value)),
      ).andThen((found) =>
        found === undefined ? AsyncResult.ok(undefined) : parsed(found),
      ),
    open: ({ organizationId, ...list }) =>
      call(
        "open_activities",
        {
          tenant: organizationId,
          owner: list.ownerId ?? null,
          due_before: instantArg(list.dueBefore) ?? null,
          page_size: list.limit ?? null,
        },
        (value) => recordsOf(value, "open_activities").map(activityOf),
      ).andThen(parsedAll),
    attachRecording: ({ activityId, fileId, ...attach }) =>
      call(
        "attach_activity_recording",
        {
          activity: activityId,
          file: fileId,
          language: attach.language ?? null,
          consent_basis: attach.consentBasis ?? null,
          notified_at: instantArg(attach.notifiedAt) ?? null,
        },
        recordingOf,
      ),
    setRecordingConsent: ({ recordingId, consentBasis, notifiedAt }) =>
      call(
        "set_activity_recording_consent",
        {
          recording: recordingId,
          consent_basis: consentBasis,
          notified_at: instantArg(notifiedAt),
        },
        recordingOf,
      ),
    recordings: (activityId) =>
      call("activity_recordings", { activity: activityId }, (value) =>
        recordsOf(value, "activity_recordings").map(recordingOf),
      ),
    transcript: ({ recordingId, ...page }) =>
      call(
        "activity_transcript",
        {
          recording: recordingId,
          after: page.after ?? null,
          page_size: page.limit ?? null,
        },
        (value) => recordsOf(value, "activity_transcript").map(segmentOf),
      ),
    saveTranscript,
    transcribe,
    transcribeJob: () => async (payload, job, signal) => {
      const result = await transcribe({
        recordingId: payload.recordingId,
        signal,
      });

      if (result.ok) {
        return;
      }

      if (job.attempts >= job.maxAttempts) {
        await fail(payload.recordingId, result.error.message);
      }

      throw new DbException(result.error);
    },
    drainRecordings: (drain = {}) =>
      service(
        "pending_activity_recordings",
        { batch: drain.batch ?? null },
        (value) => (Array.isArray(value) ? value.map(textOf) : []),
      ).andThen((ids) =>
        AsyncResult.from(async () => {
          let done = 0;

          for (const id of ids) {
            if (drain.signal?.aborted) {
              break;
            }

            const result = await transcribe({
              recordingId: id,
              ...(drain.signal === undefined ? {} : { signal: drain.signal }),
            });

            if (result.ok) {
              done += 1;
            } else {
              await fail(id, result.error.message);
            }
          }

          return ok(done);
        }),
      ),
    notes: (activityId) =>
      call("activity_notes", { activity: activityId }, (value) =>
        value === null ? undefined : notesOf(value),
      ),
    saveNotes: ({ activityId, notes }) =>
      call(
        "upsert_activity_notes",
        { activity: activityId, notes: notesArg(notes, "member", undefined) },
        notesOf,
      ),
    summarize: ({ activityId, ...summarizeOptions }) => {
      if (noteTaker === undefined) {
        return missing("note taker", "ACTIVITY_NO_NOTE_TAKER");
      }

      return call(
        "activity_with_transcripts",
        { activity: activityId },
        (value) => value,
      )
        .andThen((value) =>
          value === null
            ? AsyncResult.err(
                dbError("not_found", "no such activity", {
                  hint: "ACTIVITY_NOT_FOUND",
                }),
              )
            : parsed(activityOf(recordOf(value, "activity")["activity"])).map(
                (activity) => ({
                  activity,
                  transcript: transcriptOf(
                    recordOf(value, "activity")["segments"],
                  ),
                }),
              ),
        )
        .andThen((input) =>
          provider("ACTIVITY_SUMMARIZE_FAILED", () =>
            noteTaker.summarize(
              input,
              summarizeOptions.signal === undefined
                ? {}
                : { signal: summarizeOptions.signal },
            ),
          ),
        )
        .andThen((notes) =>
          call(
            "upsert_activity_notes",
            {
              activity: activityId,
              notes: notesArg(notes, "ai", noteTaker.model),
            },
            notesOf,
          ),
        );
    },
  };

  return withBlockHooks(client, options.hooks, {
    block: "activities",
    ...(options.logger ? { logger: options.logger } : {}),
  });
}
