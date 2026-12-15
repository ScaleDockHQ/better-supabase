import type {
  Attributes,
  Histogram,
  Meter,
  Span,
  Tracer,
} from "@opentelemetry/api";

import {
  context,
  metrics,
  propagation,
  SpanKind,
  SpanStatusCode,
  trace,
} from "@opentelemetry/api";

import type {
  DecisionEvent,
  DecisionSink,
  ToolTracer,
} from "../core/decision.ts";
import type { DbError } from "../core/errors.ts";
import type { EventHub } from "../core/events.ts";
import type { Executor } from "../core/executor.ts";
import type { Plugin } from "../core/plugin.ts";
import type { Operation } from "../ir/types.ts";

import { blockEventAttributes } from "../core/block-events.ts";
import { definePlugin } from "../core/plugin.ts";
import { SPEC_PINS } from "../core/spec-pins.ts";
import { VERSION } from "../core/version.ts";
import { INSTRUMENTATION_NAME } from "./instrumentation.ts";

export type { ContentCapture } from "./gen-ai-content.ts";

export {
  type RecordedEvaluation,
  traceEvaluations,
} from "./gen-ai-evaluation.ts";

export type {
  GenAiEmbedEnd,
  GenAiEmbedStart,
  GenAiModelCallEnd,
  GenAiModelCallStart,
  GenAiOptions,
  GenAiTelemetry,
  GenAiTelemetryOptions,
  GenAiToolEvent,
  RetrievalClient,
  TracedAgent,
} from "./gen-ai.ts";

export {
  genAiProviderName,
  genAiTelemetry,
  traceAgentRun,
  traceRetrieval,
} from "./gen-ai.ts";

export { GEN_AI_SCHEMA_URL, INSTRUMENTATION_NAME } from "./instrumentation.ts";

/**
 * OpenTelemetry semantic conventions version the database attributes follow.
 * The `gen_ai.*` ones follow `SPEC_PINS.otelGenAi`.
 */
export const SEMCONV_VERSION: typeof SPEC_PINS.otelSemconv =
  SPEC_PINS.otelSemconv;

export interface OtelOptions {
  readonly tracer?: Tracer;
  readonly meter?: Meter;
  /** Extra attributes on every span, e.g. `{ 'service.namespace': 'crm' }`. */
  readonly attributes?: Attributes;
  /** Set `false` to skip the duration histogram. */
  readonly metrics?: boolean;
  /**
   * The database name in `db.namespace` (`{database}|{schema}`). Supabase names
   * it `postgres`, the default for Postgres executors.
   */
  readonly database?: string;
  /**
   * `server.address` and `server.port` on spans and metrics, e.g. the project
   * host.
   */
  readonly server?: { readonly address: string; readonly port?: number };
}

/** A five-character SQLSTATE; PostgREST's own codes (`PGRST116`) are not one. */
const SQLSTATE = /^[0-9A-Z]{5}$/;

function serverAttributes(server: OtelOptions["server"]): Attributes {
  if (!server) {
    return {};
  }

  return server.port === undefined
    ? { "server.address": server.address }
    : { "server.address": server.address, "server.port": server.port };
}

const OPERATION_NAME: { readonly [K in Operation["kind"]]: string } = {
  select: "SELECT",
  insert: "INSERT",
  update: "UPDATE",
  delete: "DELETE",
};

function operationName(op: Operation): string {
  if (op.kind === "insert" && op.onConflict?.action === "update") {
    return "UPSERT";
  }

  if (op.kind === "select" && op.head) {
    return "COUNT";
  }

  return OPERATION_NAME[op.kind];
}

function systemOf(executor: Executor): string {
  return executor.name === "postgrest" || executor.name === "postgres"
    ? "postgresql"
    : executor.name;
}

/**
 * Database client spans and metrics for every repository operation, using the
 * OpenTelemetry database conventions. Filter values and row data are never
 * recorded; `db.query.summary` is `SELECT customers`.
 *
 * ```ts
 * const betterSupabase = createSupabase(schema).use(otel());
 * ```
 */
export function otel(options: OtelOptions = {}): Plugin<"otel"> {
  const tracer =
    options.tracer ?? trace.getTracer(INSTRUMENTATION_NAME, VERSION);

  let histogram: Histogram | undefined;

  if (options.metrics !== false) {
    const meter =
      options.meter ?? metrics.getMeter(INSTRUMENTATION_NAME, VERSION);

    histogram = meter.createHistogram("db.client.operation.duration", {
      unit: "s",
      description: "Duration of database client operations.",
      advice: {
        explicitBucketBoundaries: [
          0.001, 0.0025, 0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5,
          10,
        ],
      },
    });
  }

  return definePlugin({
    name: "otel",
    enforce: "post",
    wrapExecutor: (executor): Executor => {
      const system = systemOf(executor);

      const database =
        options.database ?? (system === "postgresql" ? "postgres" : undefined);

      const server = serverAttributes(options.server);

      /** Span and metric attributes per table and operation, built once. */
      const described = new Map<
        string,
        {
          readonly summary: string;
          readonly attributes: Attributes;
          readonly metric: Attributes;
        }
      >();

      const describe = (op: Operation) => {
        const operation = operationName(op);
        const key = `${op.table.key}:${operation}`;
        let entry = described.get(key);

        if (!entry) {
          const summary = `${operation} ${op.table.name}`;
          entry = {
            summary,
            attributes: {
              ...options.attributes,
              "db.system.name": system,
              "db.namespace": database
                ? `${database}|${op.table.schema}`
                : op.table.schema,
              "db.collection.name": op.table.name,
              "db.operation.name": operation,
              "db.query.summary": summary,
              "better_supabase.executor": executor.name,
              ...server,
            },
            metric: {
              ...server,
              "db.system.name": system,
              "db.collection.name": op.table.name,
              "db.operation.name": operation,
            },
          };
          described.set(key, entry);
        }

        return entry;
      };

      const failed = (span: Span, error: DbError): string => {
        span.setAttributes({
          "error.type": error.kind,
          ...(error.code && SQLSTATE.test(error.code)
            ? { "db.response.status_code": error.code }
            : {}),
        });
        span.setStatus({ code: SpanStatusCode.ERROR, message: error.message });

        return error.kind;
      };

      // One executor serves one request's connection, so these count its round
      // trips: a call that starts while none is in flight begins a new one.
      let inFlight = 0;
      let roundTrips = 0;
      let calls = 0;

      /** Runs `run` in a client span; `settle` returns the error type, if any. */
      const traced = <T>(
        summary: string,
        attributes: Attributes,
        metric: Attributes,
        run: () => Promise<T>,
        settle: (span: Span, result: T) => string | undefined,
      ): Promise<T> => {
        const started = performance.now();

        if (inFlight === 0) {
          roundTrips += 1;
        }

        inFlight += 1;
        calls += 1;

        return tracer.startActiveSpan(
          summary,
          {
            kind: SpanKind.CLIENT,
            attributes: {
              ...attributes,
              "better_supabase.db.round_trips": roundTrips,
              "better_supabase.db.waves": roundTrips,
              "better_supabase.db.calls": calls,
            },
          },
          async (span) => {
            const finish = (errorType?: string) => {
              inFlight -= 1;
              histogram?.record(
                (performance.now() - started) / 1000,
                errorType ? { ...metric, "error.type": errorType } : metric,
              );
              span.end();
            };

            try {
              const result = await run();
              finish(settle(span, result));

              return result;
            } catch (cause) {
              const error =
                cause instanceof Error ? cause : new Error(String(cause));

              span.recordException(error);
              span.setAttribute("error.type", error.name);
              span.setStatus({
                code: SpanStatusCode.ERROR,
                message: error.message,
              });
              finish(error.name);
              throw cause;
            }
          },
        );
      };

      const base: Attributes = {
        ...options.attributes,
        "db.system.name": system,
        "better_supabase.executor": executor.name,
        ...server,
      };

      const baseMetric: Attributes = { ...server, "db.system.name": system };
      const rpc = executor.rpc?.bind(executor);
      const batch = executor.batch?.bind(executor);

      /**
       * Semantic conventions name a batch `BATCH <operation>` when every
       * operation shares it.
       */
      const describeBatch = (ops: readonly Operation[]) => {
        const [single, ...rest] = ops;

        // One operation is not a batch, whichever call carried it.
        if (single && rest.length === 0) {
          return describe(single);
        }

        const [only, ...others] = new Set(ops.map(operationName));

        const operation =
          only && others.length === 0 ? `BATCH ${only}` : "BATCH";

        const [first, ...otherTables] = new Set(ops.map((op) => op.table));
        const table = otherTables.length === 0 ? first : undefined;
        const summary = table ? `${operation} ${table.name}` : operation;

        const shared: Attributes = {
          "db.operation.name": operation,
          ...(table ? { "db.collection.name": table.name } : {}),
        };

        return {
          summary,
          attributes: {
            ...base,
            ...(table
              ? {
                  "db.namespace": database
                    ? `${database}|${table.schema}`
                    : table.schema,
                }
              : {}),
            ...shared,
            "db.query.summary": summary,
            "db.operation.batch.size": ops.length,
          },
          metric: { ...baseMetric, ...shared },
        };
      };

      return {
        ...executor,
        name: executor.name,
        execute(op, executeContext) {
          const { summary, attributes, metric } = describe(op);

          return traced(
            summary,
            attributes,
            metric,
            () => executor.execute(op, executeContext),
            (span, result) => {
              if (!result.ok) {
                return failed(span, result.error);
              }

              if (span.isRecording()) {
                span.setAttribute(
                  "db.response.returned_rows",
                  result.data.rows.length,
                );
              }

              return;
            },
          );
        },
        ...(rpc
          ? {
              rpc(name, args, rpcContext) {
                const summary = `EXECUTE ${name}`;

                return traced(
                  summary,
                  {
                    ...base,
                    "db.namespace": database
                      ? `${database}|${rpcContext.schema}`
                      : rpcContext.schema,
                    "db.operation.name": "EXECUTE",
                    "db.stored_procedure.name": name,
                    "db.query.summary": summary,
                  },
                  {
                    ...baseMetric,
                    "db.operation.name": "EXECUTE",
                    "db.stored_procedure.name": name,
                  },
                  () => rpc(name, args, rpcContext),
                  (span, result) =>
                    result.ok ? undefined : failed(span, result.error),
                );
              },
            }
          : {}),
        ...(batch
          ? {
              batch(ops, executeContext) {
                const { summary, attributes, metric } = describeBatch(ops);

                return traced(
                  summary,
                  attributes,
                  metric,
                  () => batch(ops, executeContext),
                  (span, results) => {
                    const failure = results.find((result) => !result.ok);

                    if (failure) {
                      return failed(span, failure.error);
                    }

                    if (span.isRecording()) {
                      span.setAttribute(
                        "db.response.returned_rows",
                        results.reduce(
                          (rows, result) =>
                            rows + (result.ok ? result.data.rows.length : 0),
                          0,
                        ),
                      );
                    }

                    return;
                  },
                );
              },
            }
          : {}),
      };
    },
  });
}

/**
 * Spans for auth resolution and session refreshes, from
 * `betterSupabase.events`. Returns a function that stops listening.
 */
export function traceAuth(
  betterSupabase: { readonly events: EventHub },
  options: Pick<OtelOptions, "tracer" | "attributes"> = {},
): () => void {
  const tracer =
    options.tracer ?? trace.getTracer(INSTRUMENTATION_NAME, VERSION);

  const offAuth = betterSupabase.events.on("auth", (event) => {
    const span = tracer.startSpan("auth.resolve", {
      kind: SpanKind.INTERNAL,
      attributes: {
        ...options.attributes,
        "better_supabase.auth.source": event.source,
        ...(event.verifications === undefined
          ? {}
          : { "better_supabase.auth.verifications": event.verifications }),
        ...(event.userId ? { "enduser.id": event.userId } : {}),
      },
    });

    if (!event.ok) {
      span.setStatus({ code: SpanStatusCode.ERROR });
    }

    span.end();
  });

  const offRefresh = betterSupabase.events.on("refresh", (event) => {
    const end = Date.now();

    const span = tracer.startSpan("auth.refresh", {
      kind: SpanKind.CLIENT,
      startTime: end - event.durationMs,
      attributes: {
        ...options.attributes,
        "better_supabase.refresh.shared": event.shared,
      },
    });

    if (!event.ok) {
      span.setStatus({ code: SpanStatusCode.ERROR });
    }

    span.end(end);
  });

  return () => {
    offAuth();
    offRefresh();
  };
}

/**
 * Records block events (`support_session.started`, `webhook_endpoint.failed`,
 * ...) with the `BLOCK_ATTRIBUTES` names: as an event on the active span, or as
 * a short `block <type>` span when there is none. Failures (`*.failed`,
 * `*.denied`) set an error status. Returns a function that stops listening.
 */
export function traceBlockEvents(
  betterSupabase: { readonly events: EventHub },
  options: Pick<OtelOptions, "tracer" | "attributes"> = {},
): () => void {
  const tracer =
    options.tracer ?? trace.getTracer(INSTRUMENTATION_NAME, VERSION);

  return betterSupabase.events.on("block", (event) => {
    const attributes = {
      ...options.attributes,
      ...blockEventAttributes(event),
    };

    const failed =
      event.type.endsWith(".failed") || event.type.endsWith(".denied");

    const active = trace.getActiveSpan();

    if (active) {
      active.addEvent(event.type, attributes);

      return;
    }

    const span = tracer.startSpan(`block ${event.type}`, {
      kind: SpanKind.INTERNAL,
      attributes,
    });

    if (failed) {
      span.setStatus({ code: SpanStatusCode.ERROR });
    }

    span.end();
  });
}

/**
 * A `fetch` that adds W3C `traceparent`/`tracestate` from the active context.
 * supabase-js propagates the trace for PostgREST, Storage and Functions with
 * `tracePropagation: true`; pass this one as `auth.fetch` for the Auth calls it
 * skips (supabase/supabase-js#2963), or as `global.fetch` to trace every
 * request.
 */
export function tracedFetch(base: typeof fetch = fetch): typeof fetch {
  return (input, init) => {
    const headers = new Headers(
      init?.headers ?? (input instanceof Request ? input.headers : undefined),
    );

    propagation.inject(context.active(), headers, {
      set: (carrier, key, value) => {
        carrier.set(key, value);
      },
    });

    return base(input, { ...init, headers });
  };
}

/**
 * A `ToolTracer` for `createMcp({ traceTool })` and the agent runtime: each
 * tool call runs inside an active `execute_tool <name>` span with the GenAI
 * attributes `gen_ai.operation.name` (`execute_tool`), `gen_ai.tool.name` and
 * `gen_ai.tool.call.id`. A throw sets an error status and `error.type`, and is
 * rethrown. Decision events from `traceDecisions` nest under it.
 */
export function traceToolCalls(
  options: Pick<OtelOptions, "tracer" | "attributes"> = {},
): ToolTracer {
  const tracer =
    options.tracer ?? trace.getTracer(INSTRUMENTATION_NAME, VERSION);

  return (tool, run) =>
    tracer.startActiveSpan(
      `execute_tool ${tool.name}`,
      {
        kind: SpanKind.INTERNAL,
        attributes: {
          ...options.attributes,
          "gen_ai.operation.name": "execute_tool",
          "gen_ai.tool.name": tool.name,
          ...(tool.callId === undefined
            ? {}
            : { "gen_ai.tool.call.id": tool.callId }),
        },
      },
      async (span) => {
        try {
          return await run();
        } catch (error) {
          span.setStatus({ code: SpanStatusCode.ERROR });
          span.setAttribute(
            "error.type",
            error instanceof Error ? error.name : "_OTHER",
          );

          throw error;
        } finally {
          span.end();
        }
      },
    );
}

/** The span event attributes of a decision. */
export function decisionAttributes(event: DecisionEvent): Attributes {
  return {
    "gen_ai.tool.name": event.tool,
    "better_supabase.decision.outcome": event.outcome,
    ...(event.permission === undefined
      ? {}
      : { "better_supabase.decision.permission": event.permission }),
    ...(event.reason === undefined
      ? {}
      : { "better_supabase.decision.reason": event.reason }),
    ...(event.principal === undefined ? {} : { "enduser.id": event.principal }),
    ...(event.actor === undefined
      ? {}
      : {
          "better_supabase.actor.kind": event.actor.kind,
          "better_supabase.actor.id": event.actor.id,
          ...(event.actor.clientId === undefined
            ? {}
            : { "better_supabase.actor.client_id": event.actor.clientId }),
        }),
    ...(event.requestId === undefined
      ? {}
      : { "better_supabase.request.id": event.requestId }),
  };
}

/**
 * An `onDecision` sink that records each decision as a
 * `better_supabase.decision` event on the active span, the `execute_tool` span
 * of `traceToolCalls` when both are set. `next` receives the event too, such as
 * an audit writer.
 */
export function traceDecisions(next?: DecisionSink): DecisionSink {
  return (event) => {
    trace
      .getActiveSpan()
      ?.addEvent("better_supabase.decision", decisionAttributes(event));

    return next?.(event);
  };
}
