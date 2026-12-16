import { isRecord } from "../block-helpers.ts";

/** What the telemetry integrations read from the event that starts an operation. */
export interface TelemetryStart {
  readonly callId: string;
  readonly operationId: string;
  readonly provider?: string;
  readonly modelId?: string;
  readonly functionId?: string;
  /** The tools of a text generation, keyed by name. */
  readonly tools?: unknown;
  readonly runtimeContext?: unknown;
  readonly providerOptions?: unknown;
}

/**
 * The rest of the first `providerOptions.gateway.tags` entry that starts with
 * `prefix`, such as the id in `org:<id>`.
 */
export function gatewayTagOf(
  event: TelemetryStart,
  prefix: string,
): string | undefined {
  const options = event.providerOptions;

  const gateway =
    isRecord(options) && isRecord(options["gateway"])
      ? options["gateway"]
      : undefined;

  const tags = gateway?.["tags"];

  if (!Array.isArray(tags)) {
    return undefined;
  }

  const tag: unknown = tags.find(
    (value: unknown) =>
      typeof value === "string" &&
      value.startsWith(prefix) &&
      value.length > prefix.length,
  );

  return typeof tag === "string" ? tag.slice(prefix.length) : undefined;
}

/**
 * The `org:` tag of `providerOptions.gateway.tags`, then
 * `runtimeContext.organizationId`.
 */
export function tenantOfEvent(event: TelemetryStart): string | undefined {
  const tagged = gatewayTagOf(event, "org:");

  if (tagged !== undefined) {
    return tagged;
  }

  const context = event.runtimeContext;
  const id = isRecord(context) ? context["organizationId"] : undefined;

  return typeof id === "string" && id.length > 0 ? id : undefined;
}

/** Calls kept in flight; the oldest are dropped when an end event never arrives. */
const MAX_IN_FLIGHT = 1000;

/** A map that drops its oldest entry past `MAX_IN_FLIGHT`. */
export function boundedMap<V>(): Map<string, V> {
  const map = new Map<string, V>();
  const set = map.set.bind(map);

  map.set = (key, value) => {
    map.delete(key);
    set(key, value);

    if (map.size > MAX_IN_FLIGHT) {
      const oldest = map.keys().next();

      if (!oldest.done) {
        map.delete(oldest.value);
      }
    }

    return map;
  };

  return map;
}
