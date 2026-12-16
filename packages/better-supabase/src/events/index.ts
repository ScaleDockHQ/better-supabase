import type { MutationNotice, EventHub } from "../core/events.ts";
import type { MutationIntent } from "../core/plugin.ts";
import type { SchemaMeta } from "../schema/types.ts";
import type {
  CloudEvent,
  CloudEventOptions,
  EventSink,
} from "./cloud-event.ts";

import { jsonReplacer } from "../core/json.ts";
import { nowInstant } from "../core/temporal.ts";
import { dataschemaOf } from "./cloud-event.ts";

export {
  blockCloudEvent,
  eventTypeOf,
  forwardBlockEvents,
} from "./cloud-event.ts";

export type {
  CloudEvent,
  CloudEventOptions,
  DataschemaContext,
  EventSink,
  ForwardBlockOptions,
} from "./cloud-event.ts";

export { eventDataschema } from "./dataschema.ts";

export type { DataschemaEvent } from "./dataschema.ts";

export const ROW_EVENT_TYPES: { readonly [K in MutationIntent]: string } = {
  insert: "dev.better-supabase.row.created",
  upsert: "dev.better-supabase.row.upserted",
  update: "dev.better-supabase.row.updated",
  delete: "dev.better-supabase.row.deleted",
  softDelete: "dev.better-supabase.row.softdeleted",
};

export interface RowEventData {
  readonly table: string;
  readonly row: Readonly<Record<string, unknown>>;
  readonly actorId?: string;
  /** The admin acting as `actorId` in an impersonation session. */
  readonly impersonatedBy?: string;
}

function subjectOf(
  meta: SchemaMeta | undefined,
  table: string,
  row: Readonly<Record<string, unknown>>,
): string | undefined {
  const key = meta?.tables[table]?.primaryKey;

  if (!key || key.length === 0) {
    return undefined;
  }

  const values = key.map((column) => row[column]);

  if (values.some((value) => value === undefined || value === null)) {
    return undefined;
  }

  return `${table}/${values.map((value) => encodeURIComponent(String(value))).join(",")}`;
}

/**
 * One CloudEvent per mutated row: `dev.better-supabase.row.created` with the
 * app-cased row and the actor in `data`, the primary key as `subject` and the
 * tenant as `partitionkey`. Writes that return no rows (soft deletes,
 * `returning: false`) send one event per known primary key, with the key as
 * `row`.
 */
export function toCloudEvents(
  notice: MutationNotice,
  options: CloudEventOptions & { readonly meta?: SchemaMeta },
): CloudEvent<RowEventData>[] {
  const intent = notice.intent ?? notice.kind;

  const type = options.typePrefix
    ? `${options.typePrefix}.row.${ROW_EVENT_TYPES[intent].split(".").at(-1)!}`
    : ROW_EVENT_TYPES[intent];

  const time = (options.now ?? nowInstant)().toString();
  const tenant = notice.tenant ?? notice.context.tenant;
  const rows = notice.rows.length > 0 ? notice.rows : (notice.keys ?? []);
  const actorId = notice.context.actor?.id;
  const impersonatedBy = notice.context.actor?.impersonator;
  const dataschema = dataschemaOf(options, { type, table: notice.table });

  return rows.map((row) => {
    const subject = subjectOf(options.meta, notice.table, row);

    return {
      specversion: "1.0",
      id: options.id?.() ?? crypto.randomUUID(),
      source: options.source,
      type,
      ...(subject ? { subject } : {}),
      time,
      datacontenttype: "application/json",
      ...dataschema,
      data: {
        table: notice.table,
        row,
        ...(actorId ? { actorId } : {}),
        ...(impersonatedBy ? { impersonatedBy } : {}),
      },
      ...(tenant ? { partitionkey: tenant } : {}),
    };
  });
}

export interface ForwardOptions extends CloudEventOptions {
  /** Only forward these tables or kinds. */
  readonly filter?: (notice: MutationNotice) => boolean;
  /** Sink failures never fail the mutation. Defaults to the `Logger`. */
  readonly onError?: (error: unknown, events: readonly CloudEvent[]) => void;
}

/**
 * Sends a CloudEvent for every mutation to `sink`. Returns a function that
 * stops forwarding. Sends in flight are tracked on `betterSupabase.events`
 * (`settled()`), which the Next adapter hands to `after()` and the edge entry
 * to `waitUntil`. Use an outbox (SQL modules) when events must not be lost.
 */
export function forwardMutations(
  betterSupabase: { readonly events: EventHub; readonly meta: SchemaMeta },
  sink: EventSink,
  options: ForwardOptions,
): () => void {
  return betterSupabase.events.on("mutation", (notice) => {
    if (options.filter && !options.filter(notice)) {
      return;
    }

    const events = toCloudEvents(notice, {
      ...options,
      meta: betterSupabase.meta,
    });

    if (events.length === 0) {
      return;
    }

    const report = (error: unknown) => {
      (
        options.onError ??
        ((cause) => {
          betterSupabase.events.logger.error("event sink failed", { cause });
        })
      )(error, events);
    };

    try {
      betterSupabase.events.track(
        Promise.resolve(sink.send(events)).catch(report),
      );
    } catch (error) {
      report(error);
    }
  });
}

export type HttpMode = "structured" | "binary" | "batch";

const STRUCTURED = "application/cloudevents+json";
const BATCH = "application/cloudevents-batch+json";

/** The HTTP protocol binding: headers and body for one event (or a batch). */
export function toHttp(
  events: CloudEvent | readonly CloudEvent[],
  mode: HttpMode = "structured",
): { headers: Record<string, string>; body: string }[] {
  // SAFETY: events is one CloudEvent or a list of them, and Array.isArray ruled
  // out the list.
  const list: readonly CloudEvent[] = Array.isArray(events)
    ? events
    : [events as CloudEvent];

  switch (mode) {
    case "batch": {
      return [
        {
          headers: { "content-type": BATCH },
          body: JSON.stringify(list, jsonReplacer),
        },
      ];
    }

    case "structured": {
      return list.map((event) => ({
        headers: { "content-type": STRUCTURED },
        body: JSON.stringify(event, jsonReplacer),
      }));
    }

    case "binary": {
      return list.map((event) => {
        const headers: Record<string, string> = {};

        for (const [key, value] of Object.entries(event)) {
          if (
            key === "data" ||
            key === "datacontenttype" ||
            value === undefined
          ) {
            continue;
          }

          headers[`ce-${key}`] = encodeURIComponent(String(value)).replaceAll(
            "%20",
            " ",
          );
        }

        headers["content-type"] = event.datacontenttype ?? "application/json";

        return {
          headers,
          body:
            event.data === undefined
              ? ""
              : JSON.stringify(event.data, jsonReplacer),
        };
      });
    }

    default: {
      const unknown: never = mode;
      throw new TypeError(`Unknown CloudEvents mode ${String(unknown)}`);
    }
  }
}

export function isCloudEvent(value: unknown): value is CloudEvent {
  if (typeof value !== "object" || value === null) {
    return false;
  }

  // SAFETY: value is a non-null object here, and every field is checked below.
  const event = value as Record<string, unknown>;

  return (
    event["specversion"] === "1.0" &&
    typeof event["id"] === "string" &&
    typeof event["source"] === "string" &&
    typeof event["type"] === "string"
  );
}

/** Reads CloudEvents from a request in any of the three HTTP modes. */
export async function fromHttp(request: Request): Promise<CloudEvent[]> {
  const contentType = request.headers.get("content-type") ?? "";
  const text = await request.text();

  if (contentType.startsWith(BATCH)) {
    const parsed: unknown = JSON.parse(text);

    if (!Array.isArray(parsed) || !parsed.every(isCloudEvent)) {
      throw new TypeError("Invalid CloudEvents batch");
    }

    return parsed;
  }

  if (contentType.startsWith(STRUCTURED)) {
    const parsed: unknown = JSON.parse(text);

    if (!isCloudEvent(parsed)) {
      throw new TypeError("Invalid CloudEvent");
    }

    return [parsed];
  }

  const event: Record<string, unknown> = {};

  for (const [key, value] of request.headers) {
    if (key.startsWith("ce-")) {
      event[key.slice(3)] = decodeURIComponent(value);
    }
  }

  if (contentType) {
    event["datacontenttype"] = contentType;
  }

  if (text) {
    // SAFETY: JSON.parse returns any; this keeps the event data unknown.
    event["data"] = contentType.includes("json")
      ? (JSON.parse(text) as unknown)
      : text;
  }

  if (!isCloudEvent(event)) {
    throw new TypeError("Request is not a CloudEvent");
  }

  return [event];
}

export interface HttpSinkOptions {
  readonly mode?: HttpMode;
  readonly headers?: Readonly<Record<string, string>>;
  readonly fetch?: typeof fetch;
  /** Abort a request that takes longer than this. Defaults to 10 seconds. */
  readonly timeoutMs?: number;
}

const HTTP_SINK_TIMEOUT_MS = 10_000;

/** POSTs events to `url`. Non-2xx responses and timeouts reject. */
export function httpSink(
  url: string | URL,
  options: HttpSinkOptions = {},
): EventSink {
  const send = options.fetch ?? fetch;

  return {
    async send(events) {
      for (const message of toHttp(events, options.mode ?? "batch")) {
        const response = await send(url, {
          method: "POST",
          headers: { ...options.headers, ...message.headers },
          body: message.body,
          signal: AbortSignal.timeout(
            options.timeoutMs ?? HTTP_SINK_TIMEOUT_MS,
          ),
        });

        if (!response.ok) {
          throw new Error(`Event sink responded ${String(response.status)}`);
        }
      }
    },
  };
}

export {
  BLOCK_ATTRIBUTES,
  blockEventAttributes,
  defineEvents,
  emitBlockEvent,
  event,
  mergeEvents,
  onBlockEvent,
} from "../core/block-events.ts";

export type {
  AgentEventData,
  AiChatEventData,
  AiProviderKeyEventData,
  AiToolEventData,
  AnnouncementEventData,
  ApiKeyEventData,
  AttachmentEventData,
  AuditRevealEventData,
  BillingEventData,
  CollaborationEventData,
  CollectionEntryEventData,
  CollectionEventData,
  SavedItemEventData,
  CommerceEventData,
  ApplicationEventData,
  EmployeeEventData,
  DealEventData,
  InvoiceEventData,
  JobEventData,
  QuoteEventData,
  SlaEventData,
  TaskEventData,
  ActivityEventData,
  ActivityAmendedEventData,
  ActivityErrorMarkedEventData,
  ActivityRecordingEventData,
  MailAccountEventData,
  MailMessageEventData,
  MailTrackingEventData,
  SegmentEventData,
  SegmentMemberEventData,
  AssignmentEventData,
  EnrichmentEventData,
  ForecastSnapshotEventData,
  PartyEventData,
  PipelineEventData,
  PipelineStageEventData,
  CommerceSubjectEventData,
  ConnectorEventData,
  CredentialEventData,
  DataExportEventData,
  FlagEventData,
  FormEventData,
  FormSubmissionEventData,
  InboxEventData,
  IncomingWebhookEventData,
  InvitationEventData,
  InviteCodeEventData,
  PushDeviceEventData,
  SaasEventData,
  SaasSubjectEventData,
  SchedulingEventData,
  ScimEventData,
  SettingEventData,
  SignatureEventData,
  SsoProviderEventData,
  StorageObjectEventData,
  SubjectEventData,
  SubjectEventType,
  TemplateApplicationEventData,
  TemplateEventData,
  TimeEntryEventData,
  TimesheetEventData,
  WorkflowEventData,
  WorkflowRunEventData,
  BlockEmit,
  BlockEvent,
  BlockEventMeta,
  BlockEventPattern,
  BlockEventsMatching,
  BlockEventType,
  EventMap,
  EventMapOf,
  Events,
  EventSpec,
  LegalHoldEventData,
  MergedEventMap,
  NotificationDeliveryEventData,
  NotificationEventData,
  OrganizationDeletionEventData,
  OrganizationDomainEventData,
  OrganizationEventData,
  SupportEventData,
  WaitlistEventData,
  WebhookEventData,
} from "../core/block-events.ts";
