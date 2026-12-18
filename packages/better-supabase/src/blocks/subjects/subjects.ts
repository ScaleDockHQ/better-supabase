import type { BlockHooks } from "../../core/block-hooks.ts";
import type { Logger } from "../../core/logger.ts";
import type { RecordRef } from "../../schema/types.ts";
import type { BlockOptions } from "../shared.ts";
import type { SubjectMembers } from "./members.ts";
import type { MyWorkKind } from "./my-work-kinds.ts";
import type { SubjectReads } from "./reads.ts";

import { withBlockHooks } from "../../core/block-hooks.ts";
import { subjectKey } from "../../core/block-subjects.ts";
import { AsyncResult, ok } from "../../core/result.ts";
import {
  applyTemporal,
  blockCall,
  instantArg,
  isRecord,
  optionalInstant,
  optionalText,
} from "../shared.ts";
import { subjectMembers } from "./members.ts";
import { MY_WORK_KINDS } from "./my-work-kinds.ts";
import { subjectReads } from "./reads.ts";

/** The most refs one `subject_titles` call takes; `resolve` splits above it. */
export const SUBJECT_TITLES_LIMIT = 500;

export interface SubjectsOptions extends BlockOptions {
  /** `withBlockHooks` hooks around the client's methods. */
  readonly hooks?: BlockHooks<Subjects>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
}

/** A subject with its title and path, from `config.recordTypes`. */
export interface ResolvedSubject extends RecordRef {
  /** The `title` column's value, when the type names one. */
  readonly title?: string;
  /** The `url` template filled in, such as `/customers/42`. */
  readonly url?: string;
}

/** A subject with the text a list shows for it (`subjects.label`). */
export interface SubjectLabel extends RecordRef {
  /** The subject's title, or its id when the caller can't read a title. */
  readonly label: string;
  /** The `url` template filled in, when the type has one. */
  readonly url?: string;
  /** `false` when no title came back: unknown type, no access or deleted. */
  readonly found: boolean;
}

/** A record page's header and tab badges, from `record_summary`. */
export interface RecordSummary extends ResolvedSubject {
  /** Rows per section the caller can read, for each installed section asked. */
  readonly counts: Readonly<Record<string, number>>;
  /** Per section, whether a row is newer than `seenAt`. */
  readonly unread: Readonly<Record<string, boolean>>;
}

export interface RecordSummaryOptions {
  /** When the caller last saw the record; every section is read without it. */
  readonly seenAt?: Temporal.Instant | null;
}

/** Combined record overview returned by `record_overview`. */
export interface RecordOverview extends ResolvedSubject {
  readonly state: unknown;
  readonly actions: readonly unknown[];
  readonly timeline: readonly unknown[];
  readonly links: readonly unknown[];
  readonly counts: Readonly<Record<string, number>>;
  readonly hidden: readonly string[];
}

export interface RecordOverviewOptions {
  readonly sections?: readonly string[];
  readonly before?: Temporal.Instant | null;
  readonly beforeId?: string | null;
  readonly pageSize?: number;
}

/** One thing waiting on the caller, from `my_work`. */
export interface MyTask {
  readonly kind: MyWorkKind;
  /** The record it is about: the work item, or the approval's subject. */
  readonly subject: RecordRef;
  /**
   * The row that put it here: the work item, approval request, reminder,
   * comment or SLA clock id.
   */
  readonly ref: string;
  readonly title?: string;
  readonly url?: string;
  /** The due date, or when it arrived. */
  readonly at?: Temporal.Instant;
}

/** The most items one `my_work` call returns. */
export const MY_WORK_LIMIT = 200;

export interface MyWorkOptions {
  /** Only this organization's work. Default: every organization. */
  readonly tenant?: string;
  /** At most this many items, newest first. Default 50, at most 200. */
  readonly pageSize?: number;
}

/** The subjects block's registry as typed calls. */
/** What `view` returns: the summary and the caller's actions on the record. */
export interface RecordView extends RecordSummary {
  readonly can: Readonly<Record<string, boolean>>;
}

/** A record bound to the subjects client. */
export interface BoundRecord {
  readonly subject: RecordRef;
  can(
    actions: readonly string[],
  ): AsyncResult<Readonly<Record<string, boolean>>>;
  view(
    input: {
      sections: readonly string[];
      actions?: readonly string[] | undefined;
    } & RecordSummaryOptions,
  ): AsyncResult<RecordView | undefined>;
}

const DEFAULT_ACTIONS: readonly string[] = ["read", "write", "delete"];

export interface Subjects {
  /**
   * Titles and paths for many subjects in one call, keyed by `subjectKey`
   * (`type:id`). A subject the caller can't read, a soft-deleted row or an
   * unknown type is left out.
   */
  resolve(
    refs: readonly RecordRef[],
  ): AsyncResult<Readonly<Record<string, ResolvedSubject>>>;
  /**
   * A label for every one of `refs`, keyed by `subjectKey` (`type:id`), for
   * reviews, segments, inboxes and portals that would show a raw id. It is
   * `resolve` with a fallback: a subject nothing names gets its id as the label
   * and `found: false`, so a caller never renders `undefined`. The titles come
   * in one `subject_titles` call per 500 refs, grouped by type in SQL.
   */
  label(
    refs: readonly RecordRef[],
  ): AsyncResult<Readonly<Record<string, SubjectLabel>>>;
  /**
   * The subject's title and path with a count and unread state for each of
   * `sections` (`comments`, `attachments`), in one round trip; `undefined` when
   * the caller can't read the subject.
   */
  summary(
    input: {
      subject: RecordRef;
      sections: readonly string[];
    } & RecordSummaryOptions,
  ): AsyncResult<RecordSummary | undefined>;
  /**
   * Combined record overview: state and actions, keyset-paged timeline, linked
   * documents, binding counts and hidden fields in one call as the caller.
   */
  overview(
    input: { subject: RecordRef } & RecordOverviewOptions,
  ): AsyncResult<RecordOverview>;
  /**
   * Which of `actions` (`read`, `write`, `delete`, or an action your
   * `subjects.<type>` config names) the caller may take on the record, decided
   * by `can_subject` in one call per action. An unknown subject answers `false`
   * for every action.
   */
  can(input: {
    subject: RecordRef;
    actions: readonly string[];
  }): AsyncResult<Readonly<Record<string, boolean>>>;
  /**
   * The record header and the caller's actions together: `summary` for
   * `sections`, and `can` for `actions` (default `["read", "write",
   * "delete"]`). `undefined` when the caller can't read the record.
   */
  view(
    input: {
      subject: RecordRef;
      sections: readonly string[];
      actions?: readonly string[] | undefined;
    } & RecordSummaryOptions,
  ): AsyncResult<RecordView | undefined>;
  /**
   * `can` and `view` bound to one record, for code that works on a single
   * record. `bsb.record(type, id)` reads as `subjects.record({ type, id })`.
   */
  record(subject: RecordRef): BoundRecord;
  /**
   * What waits on the caller across the installed blocks, newest first: open
   * work items assigned to them, approvals they can decide, their reminders
   * sent this week, recent mentions and SLA clocks warned on their work.
   */
  myWork(options?: MyWorkOptions): AsyncResult<readonly MyTask[]>;
  /**
   * The record's team, for types with `config.recordTypes.<type>.team`: add,
   * end and list memberships, and the records the caller is on the team of.
   * `hooks` don't wrap these.
   */
  readonly members: SubjectMembers;
  /**
   * The read log, for types with `config.recordTypes.<type>.auditReads`: log a
   * read with its purpose, and list who read a record. `hooks` don't wrap
   * these.
   */
  readonly reads: SubjectReads;
}

function resolvedOf(value: unknown): ResolvedSubject | undefined {
  if (!isRecord(value)) {
    return undefined;
  }

  const type = optionalText(value["type"]);
  const id = optionalText(value["id"]);

  if (type === undefined || id === undefined) {
    return undefined;
  }

  const title = optionalText(value["title"]);
  const url = optionalText(value["url"]);

  return {
    type,
    id,
    ...(title === undefined ? {} : { title }),
    ...(url === undefined ? {} : { url }),
  };
}

function numbersOf(value: unknown): Record<string, number> {
  return isRecord(value)
    ? Object.fromEntries(
        Object.entries(value).flatMap(([key, each]) =>
          typeof each === "number" ? [[key, each]] : [],
        ),
      )
    : {};
}

function flagsOf(value: unknown): Record<string, boolean> {
  return isRecord(value)
    ? Object.fromEntries(
        Object.entries(value).flatMap(([key, each]) =>
          typeof each === "boolean" ? [[key, each]] : [],
        ),
      )
    : {};
}

function summaryOf(value: unknown): RecordSummary | undefined {
  const resolved = resolvedOf(value);

  return resolved === undefined || !isRecord(value)
    ? undefined
    : {
        ...resolved,
        counts: numbersOf(value["counts"]),
        unread: flagsOf(value["unread"]),
      };
}

function workOf(value: unknown): MyTask | undefined {
  if (!isRecord(value)) {
    return undefined;
  }

  const kind = MY_WORK_KINDS.find((each) => each === value["kind"]);
  const subject = resolvedOf(value["subject"]);
  const ref = optionalText(value["ref"]);

  if (kind === undefined || subject === undefined || ref === undefined) {
    return undefined;
  }

  const title = optionalText(value["title"]);
  const url = optionalText(value["url"]);
  const at = optionalInstant(value["at"]);

  return {
    kind,
    subject: { type: subject.type, id: subject.id },
    ref,
    ...(title === undefined ? {} : { title }),
    ...(url === undefined ? {} : { url }),
    ...(at === undefined ? {} : { at }),
  };
}

const workList = (value: unknown): MyTask[] =>
  (Array.isArray(value) ? value : []).flatMap((row) => {
    const item = workOf(row);

    return item === undefined ? [] : [item];
  });

const resolvedList = (value: unknown): ResolvedSubject[] =>
  (Array.isArray(value) ? value : []).flatMap((row) => {
    const resolved = resolvedOf(row);

    return resolved === undefined ? [] : [resolved];
  });

/**
 * `label` over any `resolve`, so `batchSubjects` labels through its joined
 * calls.
 */
export function labelsOf(
  resolve: Subjects["resolve"],
  refs: readonly RecordRef[],
): AsyncResult<Readonly<Record<string, SubjectLabel>>> {
  return AsyncResult.from(async () => {
    const resolved = await resolve(refs);

    if (!resolved.ok) {
      return resolved;
    }

    const labels: Record<string, SubjectLabel> = {};

    for (const ref of refs) {
      const key = subjectKey(ref);
      const found = resolved.data[key];
      const title = found?.title;
      const named = title !== undefined && title !== "";

      labels[key] = {
        type: ref.type,
        id: ref.id,
        label: named ? title : ref.id,
        ...(found?.url === undefined ? {} : { url: found.url }),
        found: named,
      };
    }

    return ok(labels);
  });
}

/**
 * The `subjects` module's `subject_titles` as a typed call, for lists and
 * mentions that show a link to each subject.
 */
export function createSubjects(options: SubjectsOptions): Subjects {
  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);

  const client: Subjects = {
    resolve: (refs) =>
      AsyncResult.from(async () => {
        const unique = [
          ...new Map(refs.map((ref) => [subjectKey(ref), ref])).values(),
        ];

        const chunks: RecordRef[][] = [];

        for (
          let start = 0;
          start < unique.length;
          start += SUBJECT_TITLES_LIMIT
        ) {
          chunks.push(unique.slice(start, start + SUBJECT_TITLES_LIMIT));
        }

        const results = await Promise.all(
          chunks.map((chunk) =>
            call(
              "subject_titles",
              { refs: chunk.map(({ type, id }) => ({ type, id })) },
              resolvedList,
            ),
          ),
        );

        const found: Record<string, ResolvedSubject> = {};

        for (const result of results) {
          if (!result.ok) {
            return result;
          }

          for (const subject of result.data) {
            found[subjectKey(subject)] = subject;
          }
        }

        return ok(found);
      }),
    label: (refs) => labelsOf((each) => hooked.resolve(each), refs),
    summary: ({ subject, sections, ...summaryOptions }) =>
      call(
        "record_summary",
        {
          subject_type: subject.type,
          subject_id: subject.id,
          sections: [...sections],
          seen_at: instantArg(summaryOptions.seenAt) ?? null,
        },
        summaryOf,
      ),
    overview: ({ subject, sections, before, beforeId, pageSize }) =>
      call(
        "record_overview",
        {
          subject_type: subject.type,
          subject_id: subject.id,
          sections: sections ? [...sections] : null,
          before: instantArg(before) ?? null,
          before_id: beforeId ?? null,
          max_rows: pageSize ?? 50,
        },
        (value): RecordOverview => {
          // SAFETY: checked non-null object before reading fields.
          const row =
            typeof value === "object" && value !== null
              ? (value as Record<string, unknown>)
              : undefined;

          if (!row) {
            return {
              ...subject,
              state: null,
              actions: [],
              timeline: [],
              links: [],
              counts: {},
              hidden: [],
            };
          }

          const title =
            typeof row["title"] === "string" ? row["title"] : undefined;

          const url = typeof row["url"] === "string" ? row["url"] : undefined;
          const rawCounts = row["counts"];
          const rawHidden = row["hidden"];

          return {
            ...subject,
            ...(title === undefined ? {} : { title }),
            ...(url === undefined ? {} : { url }),
            state: row["state"] ?? null,
            actions: Array.isArray(row["actions"]) ? row["actions"] : [],
            timeline: Array.isArray(row["timeline"]) ? row["timeline"] : [],
            links: Array.isArray(row["links"]) ? row["links"] : [],
            // SAFETY: checked non-null object above; RPC returns numeric counts.
            counts:
              typeof rawCounts === "object" && rawCounts !== null
                ? (rawCounts as Readonly<Record<string, number>>)
                : {},
            hidden: Array.isArray(rawHidden)
              ? rawHidden.filter((v): v is string => typeof v === "string")
              : [],
          };
        },
      ),
    can: ({ subject, actions }) =>
      AsyncResult.from(async () => {
        const answers = await Promise.all(
          actions.map(async (action) => {
            const answer = await call(
              "can_subject",
              { subject_type: subject.type, subject_id: subject.id, action },
              (value) => value === true,
            );

            return answer.ok ? ok([action, answer.data] as const) : answer;
          }),
        );

        const entries: (readonly [string, boolean])[] = [];

        for (const answer of answers) {
          if (!answer.ok) {
            return answer;
          }

          entries.push(answer.data);
        }

        return ok(Object.fromEntries(entries));
      }),
    view: ({ subject, sections, actions = DEFAULT_ACTIONS, ...rest }) =>
      AsyncResult.from(async () => {
        const [header, allowed] = await Promise.all([
          hooked.summary({ subject, sections, ...rest }),
          hooked.can({ subject, actions }),
        ]);

        if (!header.ok) {
          return header;
        }

        if (!allowed.ok) {
          return allowed;
        }

        return ok(
          header.data === undefined
            ? undefined
            : { ...header.data, can: allowed.data },
        );
      }),
    record: (subject) => ({
      subject,
      can: (actions) => hooked.can({ subject, actions }),
      view: (input) => hooked.view({ subject, ...input }),
    }),
    myWork: (workOptions = {}) =>
      call(
        "my_work",
        {
          tenant: workOptions.tenant ?? null,
          page_size: workOptions.pageSize ?? 50,
        },
        workList,
      ),
    members: subjectMembers(call),
    reads: subjectReads(call),
  };

  // Helpers call the hooked client, so app hooks see each step.
  const hooked: Subjects = withBlockHooks(client, options.hooks, {
    block: "subjects",
    ...(options.logger ? { logger: options.logger } : {}),
  });

  return hooked;
}
