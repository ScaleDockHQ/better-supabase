import type {
  Attributes,
  Context,
  Meter,
  MetricOptions,
  Span,
  SpanKind,
  SpanOptions,
  SpanStatusCode,
  Tracer,
} from "@opentelemetry/api";

import { trace } from "@opentelemetry/api";

export interface RecordedSpan {
  readonly name: string;
  readonly kind: SpanKind | undefined;
  readonly attributes: Attributes;
  /** The name of the span it was started under. */
  readonly parent: string | undefined;
  readonly events: { name: string; attributes: Attributes }[];
  status?: SpanStatusCode;
  ended: number;
}

export interface RecordedMetric {
  readonly name: string;
  readonly unit: string | undefined;
  readonly value: number;
  readonly attributes: Attributes;
}

export interface TelemetryRecorder {
  readonly tracer: Tracer;
  readonly meter: Meter;
  readonly spans: RecordedSpan[];
  readonly metrics: RecordedMetric[];
  /** The bucket boundaries each histogram was made with. */
  readonly buckets: Record<string, readonly number[] | undefined>;
}

/** A tracer and a meter that keep what they were given, parents included. */
export function telemetryRecorder(): TelemetryRecorder {
  const spans: RecordedSpan[] = [];
  const metrics: RecordedMetric[] = [];
  const buckets: Record<string, readonly number[] | undefined> = {};
  const records = new WeakMap<Span, RecordedSpan>();

  const tracer = {
    startSpan: (name: string, options: SpanOptions, parent?: Context): Span => {
      const above = parent === undefined ? undefined : trace.getSpan(parent);

      const record: RecordedSpan = {
        name,
        kind: options.kind,
        attributes: { ...options.attributes },
        parent: above === undefined ? undefined : records.get(above)?.name,
        events: [],
        ended: 0,
      };

      const span = {
        setAttribute: (key: string, value: never) => {
          record.attributes[key] = value;

          return span;
        },
        setAttributes: (values: Attributes) => {
          Object.assign(record.attributes, values);

          return span;
        },
        addEvent: (event: string, attributes: Attributes = {}) => {
          record.events.push({ name: event, attributes });

          return span;
        },
        setStatus: ({ code }: { code: SpanStatusCode }) => {
          record.status = code;

          return span;
        },
        end: () => {
          record.ended += 1;
        },
      } as unknown as Span;

      records.set(span, record);
      spans.push(record);

      return span;
    },
  } as unknown as Tracer;

  const instrument = (name: string, options?: MetricOptions) => {
    buckets[name] = options?.advice?.explicitBucketBoundaries;

    const write = (value: number, attributes: Attributes = {}) => {
      metrics.push({ name, unit: options?.unit, value, attributes });
    };

    return { record: write, add: write };
  };

  const meter = {
    createHistogram: instrument,
    createCounter: instrument,
  } as unknown as Meter;

  return { tracer, meter, spans, metrics, buckets };
}
