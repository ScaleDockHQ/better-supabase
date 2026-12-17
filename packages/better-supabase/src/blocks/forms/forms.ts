import type { BlockFields, FieldsOf } from "../../core/block-fields.ts";
import type {
  Count,
  FacetResult,
  ListPage,
  PageOptions,
} from "../../core/block-helpers.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type {
  FormDefinition,
  FormJsonSchema,
} from "../../core/contracts/form-definition.ts";
import type {
  CountOptions,
  FacetOptions,
  RequiredTenantOption,
} from "../../core/entity-list.ts";
import type { ErrorMapper } from "../../core/errors.ts";
import type { Logger } from "../../core/logger.ts";
import type { StandardSchemaV1 } from "../../core/standard.ts";
import type { BlockTemporalOptions } from "../shared.ts";
import type { FormAttribution } from "./attribution.ts";
import type { FormScore } from "./scoring.ts";
import type { FormAnswers } from "./validate.ts";

import { blockFields } from "../../core/block-fields.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import { isFormDefinition } from "../../core/contracts/form-definition.ts";
import { entityList, tenantOrOption } from "../../core/entity-list.ts";
import { AsyncResult, ok } from "../../core/result.ts";
import {
  applyTemporal,
  blockCall,
  enumOrThrow,
  instantArg,
  isRecord,
  optionalInstant,
  optionalText,
  recordOf,
  recordOrEmpty,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";
import { formListSurface, formSubmissionListSurface } from "./lists.ts";

export interface FormsOptions<
  S extends StandardSchemaV1 | undefined = undefined,
> extends BlockTemporalOptions {
  readonly transport: BlockTransport;
  /**
   * The module schema, or its API schema: `defineBlocks` passes it from
   * `blocks.generated.ts`.
   */
  readonly schema?: string;
  /**
   * A Standard Schema for the forms' extra columns (columns the app's schema
   * files add to the table), keyed by column name. It types and parses `fields`
   * on reads and validates them on `create` and `update`.
   */
  readonly fields?: S;
  /** `withBlockHooks` hooks around the client's methods. */
  readonly hooks?: NoInfer<BlockHooks<Forms<FieldsOf<S>>>>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
  readonly mappers?: readonly ErrorMapper[];
}

export type FormStatus = "draft" | "open" | "closed" | "archived";

export type FormSubmissionStatus =
  | "draft"
  | "submitted"
  | "accepted"
  | "rejected";

export type FormSubmissionSource = "member" | "public" | "service";

/** A form. `F` types the extra columns the `fields` schema describes. */
export interface Form<F extends object = Record<never, never>> {
  readonly id: string;
  readonly organizationId: string;
  readonly key: string;
  readonly title: string;
  readonly description?: string;
  readonly status: FormStatus;
  readonly currentVersionId?: string;
  readonly createdBy?: string;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
  /**
   * The app's extra columns (the columns the app's schema files add), by column
   * name.
   */
  readonly fields: Readonly<Record<string, unknown>> & F;
}

/** One published definition and the JSON Schema generated from it. */
export interface FormVersion {
  readonly id: string;
  readonly formId: string;
  readonly number: number;
  /** The definition with its custom fields copied in. */
  readonly definition: FormDefinition;
  readonly schema: FormJsonSchema;
  readonly createdBy?: string;
  readonly createdAt: Temporal.Instant;
}

/** A form with its current version, from `get`. */
export interface FormDetail<
  F extends object = Record<never, never>,
> extends Form<F> {
  readonly version?: FormVersion;
}

/** What `getPublic` shows a respondent who holds the link. */
export interface PublicForm {
  readonly id: string;
  readonly title: string;
  readonly description?: string;
  readonly version: Omit<FormVersion, "createdBy">;
}

export interface FormSubmission {
  readonly id: string;
  readonly organizationId: string;
  readonly formId: string;
  readonly versionId: string;
  /** The record the submission belongs to, or the one its handler created. */
  readonly subjectType?: string;
  readonly subjectId?: string;
  readonly respondentId?: string;
  readonly answers: FormAnswers;
  readonly status: FormSubmissionStatus;
  readonly source: FormSubmissionSource;
  readonly reviewedBy?: string;
  readonly reviewedAt?: Temporal.Instant;
  /** Set while the submission is archived; `submissionPage` hides it. */
  readonly archivedAt?: Temporal.Instant;
  readonly createdAt: Temporal.Instant;
  readonly submittedAt?: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
  /**
   * The grade Postgres gave a submission to a scored version; `undefined` for a
   * draft or a form without correct answers.
   */
  readonly score?: FormScore;
  /** Where a public submission came from, as `submitPublic` received it. */
  readonly attribution?: FormAttribution;
}

/** The NPS counts of one period, or of every answer. */
export interface NpsCounts {
  readonly responses: number;
  readonly promoters: number;
  readonly passives: number;
  readonly detractors: number;
  /** From -100 to 100, to one decimal; `undefined` without responses. */
  readonly score?: number;
}

export interface NpsPeriod extends NpsCounts {
  /** The period's first instant (UTC). */
  readonly start: Temporal.Instant;
}

/** `nps`: the counts over every answer, and per period with a `bucket`. */
export interface FormNps extends NpsCounts {
  /** The `nps` field the counts are for. */
  readonly field: string;
  readonly periods: readonly NpsPeriod[];
}

export type NpsBucket = "day" | "week" | "month" | "quarter" | "year";

export interface NpsOptions {
  /** Default: the current version's first `nps` field. */
  readonly field?: string;
  /** Submissions from this instant on. */
  readonly since?: Temporal.Instant;
  /** Submissions before this instant. */
  readonly until?: Temporal.Instant;
  /** Adds `periods`, by UTC day, week, month, quarter or year. */
  readonly bucket?: NpsBucket;
}

/** One field of `results`. */
export interface FormFieldResult {
  readonly key: string;
  readonly label: string;
  readonly type: string;
  /** How many submissions answered the field. */
  readonly responses: number;
  /**
   * The answers per value: for `option`, `bool`, `scale` and `nps` fields, and
   * for each chosen value of a `multi` field.
   */
  readonly counts?: Readonly<Record<string, number>>;
  /** A `matrix` field: row value to column value to the number of answers. */
  readonly rows?: Readonly<Record<string, Readonly<Record<string, number>>>>;
  /** The numeric answers of `number`, `integer`, `scale` and `nps` fields. */
  readonly average?: number;
  readonly min?: number;
  readonly max?: number;
}

/** `results`: what a survey's submissions answered. */
export interface FormResults {
  readonly submissions: number;
  /** Submissions that passed `scoring.passMark`. */
  readonly passed: number;
  /**
   * The average score as a share of the points on offer, to one decimal;
   * `undefined` for a form without correct answers.
   */
  readonly averagePercent?: number;
  readonly fields: readonly FormFieldResult[];
}

export interface ResultsOptions {
  /** Submissions from this instant on. */
  readonly since?: Temporal.Instant;
  /** Submissions before this instant. */
  readonly until?: Temporal.Instant;
}

/** The attempt `startPublic` saves, for a form with a time limit. */
export interface PublicAttempt {
  /** Pass it to `submitPublic` as `submissionId`. */
  readonly id: string;
  readonly startedAt: Temporal.Instant;
  /** Seconds from `startedAt` to submit; `undefined` for an untimed form. */
  readonly timeLimit?: number;
}

export interface PublicSubmission {
  readonly id: string;
  readonly status: FormSubmissionStatus;
  readonly submittedAt?: Temporal.Instant;
}

export interface FormInput<F extends object = Record<never, never>> {
  readonly organizationId: string;
  /** Unique in the organization; lowercase letters, digits, `_` and `-`. */
  readonly key: string;
  readonly title: string;
  readonly description?: string;
  /** Values for the extra columns, by column name. */
  readonly fields?: Partial<F> & Readonly<Record<string, unknown>>;
}

export interface FormUpdate<F extends object = Record<never, never>> {
  readonly title?: string;
  readonly description?: string;
  readonly status?: FormStatus;
  /**
   * Values for the extra columns, by column name; the ones left out keep their
   * value.
   */
  readonly fields?: Partial<F> & Readonly<Record<string, unknown>>;
}

export interface SubmitOptions {
  /** Links the submission to a record, such as the deal it is about. */
  readonly subjectType?: string;
  readonly subjectId?: string;
  /** Continues the caller's draft. */
  readonly submissionId?: string;
  /** Saves without validating; submit again without `draft` to finish. */
  readonly draft?: boolean;
}

export interface PublicSubmitOptions {
  /**
   * Passed to the `before_public_form_submission` hook, such as a Turnstile
   * token.
   */
  readonly botToken?: string;
  /** The attempt `startPublic` returned, which a timed form needs. */
  readonly submissionId?: string;
  /**
   * Where the visitor came from, from `attributionFrom`. A lead form stores it
   * on the contact and its timeline entry.
   */
  readonly attribution?: FormAttribution;
}

/** `F` types the forms' extra columns, from the `fields` schema. */
export interface Forms<F extends object = Record<never, never>> {
  create(input: FormInput<F>): AsyncResult<Form<F>>;
  update(input: { id: string; update: FormUpdate<F> }): AsyncResult<Form<F>>;
  /** Publishes a definition as the form's next version and makes it current. */
  publish(input: {
    formId: string;
    definition: FormDefinition;
  }): AsyncResult<FormVersion>;
  get(id: string): AsyncResult<FormDetail<F>>;
  getVersion(versionId: string): AsyncResult<FormVersion>;
  /** A capped convenience; `page` pages by keyset (ADR 1077). */
  list(
    input: { organizationId: string; readonly limit?: number } & {
      readonly status?: FormStatus;
    },
  ): AsyncResult<readonly Form<F>[]>;
  /**
   * One keyset page of the organization's forms, newest first. Sort by
   * `createdAt`, `title` or `key`; filter by `status`; `q` searches the title
   * and the key.
   */
  page(
    options: PageOptions & RequiredTenantOption,
  ): AsyncResult<ListPage<Form<F>>>;
  /** The values of each facet (`status`) and how many forms hold each. */
  facets(
    options: FacetOptions & RequiredTenantOption,
  ): AsyncResult<readonly FacetResult[]>;
  /** How many forms match the page's filters. */
  count(options: CountOptions & RequiredTenantOption): AsyncResult<Count>;
  /** Submits answers to the form's current version; Postgres validates them. */
  submit(
    input: { formId: string; answers: FormAnswers } & SubmitOptions,
  ): AsyncResult<FormSubmission>;
  /** The open form behind a share link, for a respondent without an account. */
  getPublic(token: string): AsyncResult<PublicForm>;
  /**
   * Starts a respondent's attempt at the form behind a share link by saving an
   * empty draft. A form with a `timeLimit` takes a submission only from such an
   * attempt, within the limit.
   */
  startPublic(token: string): AsyncResult<PublicAttempt>;
  submitPublic(
    input: { token: string; answers: FormAnswers } & PublicSubmitOptions,
  ): AsyncResult<PublicSubmission>;
  getSubmission(id: string): AsyncResult<FormSubmission>;
  /**
   * One keyset page of the organization's submissions, newest first. `filters`
   * takes `formId`, `status` and `respondentId` as lists and `includeArchived:
   * ["true"]`; `q` is a text match in the answers. Reviewers see every
   * submission and everyone else their own.
   */
  submissionPage(
    options: PageOptions & RequiredTenantOption,
  ): AsyncResult<ListPage<FormSubmission>>;
  /** The values of each facet (`status`, `formId`) under the page's filters. */
  submissionFacets(
    options: FacetOptions & RequiredTenantOption,
  ): AsyncResult<readonly FacetResult[]>;
  /** How many submissions match the page's filters. */
  submissionCount(
    options: CountOptions & RequiredTenantOption,
  ): AsyncResult<Count>;
  review(input: {
    id: string;
    status: "accepted" | "rejected" | "submitted";
  }): AsyncResult<FormSubmission>;
  /**
   * Hides a submitted, accepted or rejected submission from the lists and
   * `nps`, keeping its answers. A draft is purged instead. Needs the review
   * permission.
   */
  archiveSubmission(id: string): AsyncResult<FormSubmission>;
  /** Brings an archived submission back to the lists. */
  restoreSubmission(id: string): AsyncResult<FormSubmission>;
  /**
   * Removes a submission for good (hard delete): reviewers any submission, a
   * respondent their own draft. `permissions.purge` gates reviewers, falling
   * back to `review`.
   */
  purgeSubmission(id: string): AsyncResult<boolean>;
  /**
   * The Net Promoter Score of the form's submitted and accepted answers, for
   * reviewers.
   */
  nps(input: { formId: string } & NpsOptions): AsyncResult<FormNps>;
  /**
   * What the submitted and accepted answers of the form's current version say,
   * per field, with counts per choice, matrix cell and scale value and the
   * average of numeric answers. For reviewers.
   */
  results(input: { formId: string } & ResultsOptions): AsyncResult<FormResults>;
}

const FORM_STATUSES: readonly FormStatus[] = [
  "draft",
  "open",
  "closed",
  "archived",
];

const SUBMISSION_STATUSES: readonly FormSubmissionStatus[] = [
  "draft",
  "submitted",
  "accepted",
  "rejected",
];

const SOURCES: readonly FormSubmissionSource[] = [
  "member",
  "public",
  "service",
];

function optional<K extends string, V>(
  key: K,
  value: V | undefined,
): { readonly [P in K]?: V } {
  // SAFETY: a one-key object literal for the key the caller names.
  return (value === undefined ? {} : { [key]: value }) as {
    readonly [P in K]?: V;
  };
}

function formOf(value: unknown, fn: string): Form {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    key: textOf(row["key"]),
    title: textOf(row["title"]),
    status: enumOrThrow(row["status"], FORM_STATUSES, "form status"),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
    ...optional("description", optionalText(row["description"])),
    ...optional("currentVersionId", optionalText(row["currentVersionId"])),
    ...optional("createdBy", optionalText(row["createdBy"])),
    fields: isRecord(row["fields"]) ? row["fields"] : {},
  };
}

function definitionOf(value: unknown, fn: string): FormDefinition {
  if (!isFormDefinition(value)) {
    throw new TypeError(`${fn} returned a definition without steps`);
  }

  return value;
}

function versionOf(value: unknown, fn: string): FormVersion {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    formId: textOf(row["formId"]),
    number: Number(row["number"]),
    definition: definitionOf(row["definition"], fn),
    // SAFETY: the stored schema is the jsonb object form_schema() generated.
    schema: recordOf(row["schema"], fn) as FormJsonSchema,
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    ...optional("createdBy", optionalText(row["createdBy"])),
  };
}

function submissionOf(value: unknown, fn: string): FormSubmission {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    formId: textOf(row["formId"]),
    versionId: textOf(row["versionId"]),
    // SAFETY: the answers column holds a jsonb object of JSON values.
    answers: recordOrEmpty(row["answers"]) as FormAnswers,
    status: enumOrThrow(
      row["status"],
      SUBMISSION_STATUSES,
      "submission status",
    ),
    source: enumOrThrow(row["source"], SOURCES, "submission source"),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
    ...optional("subjectType", optionalText(row["subjectType"])),
    ...optional("subjectId", optionalText(row["subjectId"])),
    ...optional("respondentId", optionalText(row["respondentId"])),
    ...optional("reviewedBy", optionalText(row["reviewedBy"])),
    ...optional("reviewedAt", optionalInstant(row["reviewedAt"])),
    ...optional("archivedAt", optionalInstant(row["archivedAt"])),
    ...optional("submittedAt", optionalInstant(row["submittedAt"])),
    ...optional("score", scoreOf(row)),
    ...optional("attribution", attributionOf(row["attribution"])),
  };
}

function attributionOf(value: unknown): FormAttribution | undefined {
  if (!isRecord(value)) {
    return undefined;
  }

  const entries = Object.entries(value).filter(
    (entry): entry is [string, string] => typeof entry[1] === "string",
  );

  return entries.length === 0 ? undefined : Object.fromEntries(entries);
}

function scoreOf(
  row: Readonly<Record<string, unknown>>,
): FormScore | undefined {
  if (row["score"] === null || row["score"] === undefined) {
    return undefined;
  }

  const passed = row["passed"];

  return {
    score: Number(row["score"]),
    maxScore: Number(row["maxScore"]),
    ...(typeof passed === "boolean" ? { passed } : {}),
  };
}

function npsCountsOf(row: Readonly<Record<string, unknown>>): NpsCounts {
  return {
    responses: Number(row["responses"]),
    promoters: Number(row["promoters"]),
    passives: Number(row["passives"]),
    detractors: Number(row["detractors"]),
    ...optional(
      "score",
      row["score"] === null || row["score"] === undefined
        ? undefined
        : Number(row["score"]),
    ),
  };
}

function npsOf(value: unknown): FormNps {
  const row = recordOf(value, "form_nps");

  return {
    ...npsCountsOf(row),
    field: textOf(row["field"]),
    periods: recordsOf(row["periods"], "form_nps").map((period) => ({
      ...npsCountsOf(period),
      start: requiredInstant(period["start"], "start"),
    })),
  };
}

function countsOf(
  value: unknown,
  what: string,
): Readonly<Record<string, number>> {
  return Object.fromEntries(
    Object.entries(recordOf(value, what)).map(([key, count]) => [
      key,
      Number(count),
    ]),
  );
}

function numberOf(value: unknown): number | undefined {
  return value === null || value === undefined ? undefined : Number(value);
}

function fieldResultOf(value: unknown): FormFieldResult {
  const row = recordOf(value, "form_results");
  const rows = row["rows"];

  return {
    key: textOf(row["key"]),
    label: textOf(row["label"]),
    type: textOf(row["type"]),
    responses: Number(row["responses"]),
    ...optional(
      "counts",
      row["counts"] === undefined
        ? undefined
        : countsOf(row["counts"], "form_results"),
    ),
    ...optional(
      "rows",
      rows === undefined
        ? undefined
        : Object.fromEntries(
            Object.entries(recordOf(rows, "form_results")).map(
              ([name, columns]) => [name, countsOf(columns, "form_results")],
            ),
          ),
    ),
    ...optional("average", numberOf(row["average"])),
    ...optional("min", numberOf(row["min"])),
    ...optional("max", numberOf(row["max"])),
  };
}

function resultsOf(value: unknown): FormResults {
  const row = recordOf(value, "form_results");

  return {
    submissions: Number(row["submissions"]),
    passed: Number(row["passed"]),
    ...optional("averagePercent", numberOf(row["averagePercent"])),
    fields: recordsOf(row["fields"], "form_results").map(fieldResultOf),
  };
}

/** The `forms` SQL module as typed calls. */
export function createForms<S extends StandardSchemaV1 | undefined = undefined>(
  options: FormsOptions<S>,
): Forms<FieldsOf<S>> {
  type F = FieldsOf<S>;

  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);
  const fields: BlockFields<F> = blockFields(options.fields, "form fields");

  const parsed = <T extends Form>(form: T): AsyncResult<T & Form<F>> =>
    AsyncResult.from(() => fields.read(form.fields)).map((value) => ({
      ...form,
      fields: value,
    }));

  /**
   * `{ fields }` for a write that sets extra columns, checked first; `{}`
   * otherwise.
   */
  const extra = (
    input: Readonly<Record<string, unknown>> | undefined,
  ): AsyncResult<{ readonly fields?: Readonly<Record<string, unknown>> }> =>
    input === undefined
      ? AsyncResult.ok({})
      : AsyncResult.from(() => fields.write({ ...input })).map((valid) => ({
          fields: valid,
        }));

  const parsedAll = (forms: readonly Form[]): AsyncResult<Form<F>[]> =>
    AsyncResult.from(async () => {
      const out: Form<F>[] = [];

      for (const form of forms) {
        const read = await parsed(form);

        if (!read.ok) {
          return read;
        }

        out.push(read.data);
      }

      return ok(out);
    });

  const entries = entityList<Form, RequiredTenantOption>({
    entity: "form",
    surface: formListSurface,
    call,
    tenant: tenantOrOption(undefined),
    fn: "list_forms",
    rowOf: formOf,
  });

  const submissions = entityList<FormSubmission, RequiredTenantOption>({
    entity: "form_submission",
    surface: formSubmissionListSurface,
    call,
    tenant: tenantOrOption(undefined),
    fn: "page_form_submissions",
    rowOf: (row, fn) => submissionOf(row, fn),
  });

  const client: Forms<F> = {
    create: (input) =>
      extra(input.fields)
        .andThen((set) =>
          call(
            "create_form",
            {
              tenant: input.organizationId,
              key: input.key,
              title: input.title,
              description: input.description ?? null,
              ...set,
            },
            (value) => formOf(value, "create_form"),
          ),
        )
        .andThen(parsed),
    update: ({ id, update }) =>
      extra(update.fields)
        .andThen((set) =>
          call(
            "update_form",
            {
              form_id: id,
              title: update.title ?? null,
              description: update.description ?? null,
              status: update.status ?? null,
              ...set,
            },
            (value) => formOf(value, "update_form"),
          ),
        )
        .andThen(parsed),
    publish: ({ formId, definition }) =>
      call("publish_form_version", { form_id: formId, definition }, (value) =>
        versionOf(value, "publish_form_version"),
      ),
    get: (id) =>
      call("get_form", { form_id: id }, (value) => {
        const row = recordOf(value, "get_form");

        return {
          ...formOf(row, "get_form"),
          ...optional(
            "version",
            row["version"] === null || row["version"] === undefined
              ? undefined
              : versionOf(row["version"], "get_form"),
          ),
        };
      }).andThen(parsed),
    getVersion: (versionId) =>
      call("get_form_version", { version_id: versionId }, (value) =>
        versionOf(value, "get_form_version"),
      ),
    list: ({ organizationId, limit, ...list }) =>
      call(
        "list_forms",
        {
          tenant: organizationId,
          filters: {
            ...(list.status === undefined ? {} : { status: list.status }),
            ...(limit === undefined ? {} : { limit }),
          },
        },
        (value) =>
          recordsOf(value, "list_forms").map((row) =>
            formOf(row, "list_forms"),
          ),
      ).andThen(parsedAll),
    page: (pageOptions) =>
      entries.page(pageOptions).andThen(async (page) => {
        const items = await parsedAll(page.items);

        return items.ok ? ok({ ...page, items: items.data }) : items;
      }),
    facets: entries.facets,
    count: entries.count,
    submit: ({ formId, answers, ...submit }) =>
      call(
        "submit_form",
        {
          form_id: formId,
          answers,
          subject_type: submit.subjectType ?? null,
          subject_id: submit.subjectId ?? null,
          submission_id: submit.submissionId ?? null,
          draft: submit.draft ?? false,
        },
        (value) => submissionOf(value, "submit_form"),
      ),
    getPublic: (token) =>
      call("get_public_form", { token }, (value) => {
        const row = recordOf(value, "get_public_form");

        return {
          id: textOf(row["id"]),
          title: textOf(row["title"]),
          version: versionOf(row["version"], "get_public_form"),
          ...optional("description", optionalText(row["description"])),
        };
      }),
    startPublic: (token) =>
      call("start_public_form", { token }, (value) => {
        const row = recordOf(value, "start_public_form");

        return {
          id: textOf(row["id"]),
          startedAt: requiredInstant(row["startedAt"], "startedAt"),
          ...optional("timeLimit", numberOf(row["timeLimit"])),
        };
      }),
    submitPublic: ({ token, answers, ...submit }) =>
      call(
        "submit_public_form",
        {
          token,
          answers,
          bot_token: submit.botToken ?? null,
          submission_id: submit.submissionId ?? null,
          attribution: submit.attribution ?? null,
        },
        (value) => {
          const row = recordOf(value, "submit_public_form");

          return {
            id: textOf(row["id"]),
            status: enumOrThrow(
              row["status"],
              SUBMISSION_STATUSES,
              "submission status",
            ),
            ...optional("submittedAt", optionalInstant(row["submittedAt"])),
          };
        },
      ),
    getSubmission: (id) =>
      call("get_form_submission", { submission_id: id }, (value) =>
        submissionOf(value, "get_form_submission"),
      ),
    submissionPage: submissions.page,
    submissionFacets: submissions.facets,
    submissionCount: submissions.count,
    review: ({ id, status }) =>
      call("review_form_submission", { submission_id: id, status }, (value) =>
        submissionOf(value, "review_form_submission"),
      ),
    archiveSubmission: (id) =>
      call("archive_form_submission", { submission_id: id }, (value) =>
        submissionOf(value, "archive_form_submission"),
      ),
    restoreSubmission: (id) =>
      call("restore_form_submission", { submission_id: id }, (value) =>
        submissionOf(value, "restore_form_submission"),
      ),
    purgeSubmission: (id) =>
      call(
        "purge_form_submission",
        { submission_id: id },
        (value) => value === true,
      ),
    nps: ({ formId, ...nps }) =>
      call(
        "form_nps",
        {
          form_id: formId,
          field: nps.field ?? null,
          since: instantArg(nps.since) ?? null,
          until: instantArg(nps.until) ?? null,
          bucket: nps.bucket ?? null,
        },
        npsOf,
      ),
    results: ({ formId, ...range }) =>
      call(
        "form_results",
        {
          form_id: formId,
          since: instantArg(range.since) ?? null,
          until: instantArg(range.until) ?? null,
        },
        resultsOf,
      ),
  };

  return withBlockHooks(client, options.hooks, {
    block: "forms",
    ...(options.logger ? { logger: options.logger } : {}),
  });
}
