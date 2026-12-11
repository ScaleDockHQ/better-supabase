import type { AiFile } from "../ai-files/types.ts";

import {
  enumOrThrow,
  optionalInstant,
  optionalText,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";

/** The queue a recording's transcription job goes on, with the jobs block. */
export const ACTIVITY_TRANSCRIBE_QUEUE = "activities.transcribe";

/**
 * The lawful bases of GDPR Article 6(1), as the consents block names them. A
 * recording needs one before it is transcribed.
 */
export const RECORDING_CONSENT_BASES = [
  "consent",
  "contract",
  "legal_obligation",
  "vital_interest",
  "public_task",
  "legitimate_interest",
] as const;

/** The GDPR lawful basis for processing a recording. */
export type RecordingConsentBasis = (typeof RECORDING_CONSENT_BASES)[number];

/** `pending` until a transcript is saved; `failed` when the transcriber gave up. */
export type ActivityRecordingStatus = "pending" | "transcribed" | "failed";

/** A call or meeting recording: an ai-files file on an activity. */
export interface ActivityRecording {
  readonly id: string;
  readonly organizationId: string;
  readonly activityId: string;
  readonly fileId: string;
  readonly filename: string;
  readonly mediaType: string;
  readonly status: ActivityRecordingStatus;
  /**
   * The lawful basis for processing the recording. With `notifiedAt` it must be
   * set before the recording is transcribed; recordings attached before it
   * existed have neither.
   */
  readonly consentBasis?: RecordingConsentBasis;
  /** When the people on the recording were told about it (GDPR Art. 13, 14). */
  readonly notifiedAt?: Temporal.Instant;
  /** A BCP 47 tag such as `en` or `nl-NL`, given or detected. */
  readonly language?: string;
  readonly durationSeconds?: number;
  /** Why the transcriber failed. */
  readonly error?: string;
  /** The transcriber's model. */
  readonly model?: string;
  readonly segmentCount: number;
  readonly createdBy?: string;
  readonly createdAt: Temporal.Instant;
  readonly transcribedAt?: Temporal.Instant;
}

/** One speaker turn of a transcript. */
export interface TranscriptSegment {
  /** 1 for the first turn. */
  readonly position: number;
  /** The speaker's label, such as `Speaker 1` or a name. */
  readonly speaker?: string;
  /** The member who spoke, when known. */
  readonly speakerUserId?: string;
  /** Milliseconds from the start of the recording. */
  readonly startMs: number;
  readonly endMs: number;
  readonly text: string;
  /** Between 0 and 1. */
  readonly confidence?: number;
}

export type TranscriptSegmentInput = Omit<TranscriptSegment, "position">;

/** What a transcriber returns and `saveTranscript` stores. */
export interface Transcript {
  /** In order; `startMs` at most `endMs`. */
  readonly segments: readonly TranscriptSegmentInput[];
  readonly language?: string;
  readonly durationSeconds?: number;
}

/** What `Transcriber.transcribe` gets for one recording. */
export interface TranscriberInput {
  readonly file: Pick<AiFile, "id" | "filename" | "mediaType">;
  /** A signed URL to the audio or video, for providers that fetch it. */
  readonly url: string;
  /** The bytes, for providers that take an upload. */
  read(): Promise<Uint8Array>;
  /** The language given when the recording was attached. */
  readonly language?: string;
}

/**
 * Turns a recording into speaker turns. Wrap any speech-to-text API or SDK in
 * the app; the block imports none.
 */
export interface Transcriber {
  /** The transcriber contract version. Omitted means 1. */
  readonly apiVersion?: 1;
  readonly model: string;
  transcribe(
    input: TranscriberInput,
    options?: { readonly signal?: AbortSignal },
  ): Promise<Transcript>;
}

/** A follow-up a note names. */
export interface ActivityActionItem {
  readonly text: string;
  readonly ownerId?: string;
  readonly dueAt?: Temporal.Instant;
}

/** What `saveNotes` stores and a note taker returns. */
export interface ActivityNotesInput {
  readonly summary: string;
  readonly actionItems?: readonly ActivityActionItem[];
}

/** The notes on an activity: a summary and the tasks its action items became. */
export interface ActivityNotes {
  readonly activityId: string;
  readonly organizationId: string;
  readonly summary: string;
  /** The tasks the action items became; empty without the tasks block. */
  readonly actionTaskIds: readonly string[];
  /** The note taker's model, for notes an AI wrote. */
  readonly model?: string;
  /** `ai` from `summarize`, `member` when a member wrote them. */
  readonly source: "ai" | "member";
  readonly createdBy?: string;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
}

/** What `NoteTaker.summarize` gets: the activity and its transcripts. */
export interface NoteTakerInput<E> {
  readonly activity: E;
  readonly transcript: readonly (TranscriptSegment & {
    readonly recordingId: string;
  })[];
}

/**
 * Writes a summary and action items for an activity from its transcripts. Wrap
 * any model in the app; the block imports no AI SDK (ADR 0010).
 */
export interface NoteTaker {
  /** The note taker contract version. Omitted means 1. */
  readonly apiVersion?: 1;
  readonly model: string;
  summarize<E>(
    input: NoteTakerInput<E>,
    options?: { readonly signal?: AbortSignal },
  ): Promise<ActivityNotesInput>;
}

const STATUSES: readonly ActivityRecordingStatus[] = [
  "pending",
  "transcribed",
  "failed",
];

const numberOf = (value: unknown): number | undefined =>
  typeof value === "number" ? value : undefined;

const defined = <T extends object>(value: {
  readonly [K in keyof T]-?: T[K] | undefined;
}): T =>
  // SAFETY: the same object without its undefined keys, which T marks optional.
  Object.fromEntries(
    Object.entries(value).filter(([, item]) => item !== undefined),
  ) as T;

export function recordingOf(value: unknown): ActivityRecording {
  const row = recordOf(value, "activity recording");

  return defined<ActivityRecording>({
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    activityId: textOf(row["activityId"]),
    fileId: textOf(row["fileId"]),
    filename: textOf(row["filename"]),
    mediaType: textOf(row["mediaType"]),
    status: enumOrThrow(row["status"], STATUSES, "recording status"),
    consentBasis:
      row["consentBasis"] === null || row["consentBasis"] === undefined
        ? undefined
        : enumOrThrow(
            row["consentBasis"],
            RECORDING_CONSENT_BASES,
            "consent basis",
          ),
    notifiedAt: optionalInstant(row["notifiedAt"]),
    language: optionalText(row["language"]),
    durationSeconds: numberOf(row["durationSeconds"]),
    error: optionalText(row["error"]),
    model: optionalText(row["model"]),
    segmentCount: numberOf(row["segmentCount"]) ?? 0,
    createdBy: optionalText(row["createdBy"]),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    transcribedAt: optionalInstant(row["transcribedAt"]),
  });
}

export function segmentOf(row: Record<string, unknown>): TranscriptSegment {
  return defined<TranscriptSegment>({
    position: numberOf(row["position"]) ?? 0,
    speaker: optionalText(row["speaker"]),
    speakerUserId: optionalText(row["speakerUserId"]),
    startMs: numberOf(row["startMs"]) ?? 0,
    endMs: numberOf(row["endMs"]) ?? 0,
    text: textOf(row["text"]),
    confidence: numberOf(row["confidence"]),
  });
}

function idsOf(value: unknown): string[] {
  return Array.isArray(value) ? value.map((id) => textOf(id)) : [];
}

export function notesOf(value: unknown): ActivityNotes {
  const row = recordOf(value, "activity notes");

  return defined<ActivityNotes>({
    activityId: textOf(row["activityId"]),
    organizationId: textOf(row["organizationId"]),
    summary: textOf(row["summary"]),
    actionTaskIds: idsOf(row["actionTaskIds"]),
    model: optionalText(row["model"]),
    source: row["source"] === "member" ? "member" : "ai",
    createdBy: optionalText(row["createdBy"]),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
  });
}

/** The jsonb `upsert_activity_notes` takes. */
export function notesArg(
  input: ActivityNotesInput,
  source: "ai" | "member",
  model: string | undefined,
): Record<string, unknown> {
  return {
    summary: input.summary,
    actionItems: (input.actionItems ?? []).map((item) =>
      defined<Record<string, unknown>>({
        text: item.text,
        ownerId: item.ownerId,
        dueAt: item.dueAt === undefined ? undefined : String(item.dueAt),
      }),
    ),
    source,
    ...(model === undefined ? {} : { model }),
  };
}

/** The segments `upsert_activity_transcript` takes. */
export function segmentsArg(
  segments: readonly TranscriptSegmentInput[],
): Record<string, unknown>[] {
  return segments.map((segment) =>
    defined<Record<string, unknown>>({
      speaker: segment.speaker,
      speakerUserId: segment.speakerUserId,
      startMs: segment.startMs,
      endMs: segment.endMs,
      text: segment.text,
      confidence: segment.confidence,
    }),
  );
}

/** The transcript rows of `activity_with_transcripts`, with their recording. */
export function transcriptOf(
  value: unknown,
): NoteTakerInput<unknown>["transcript"] {
  return recordsOf(value, "transcript").map((row) => ({
    ...segmentOf(row),
    recordingId: textOf(row["recordingId"]),
  }));
}
