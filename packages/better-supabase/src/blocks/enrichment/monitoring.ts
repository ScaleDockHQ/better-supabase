import type {
  AsyncResult as AsyncResultType,
  Result,
} from "../../core/result.ts";

import { portOf } from "../../core/block-helpers.ts";
import { dbError } from "../../core/errors.ts";
import { AsyncResult, err, ok } from "../../core/result.ts";

/** The address of a business as a registry holds it. */
export interface RegistryAddress {
  readonly street?: string;
  readonly postalCode?: string;
  readonly city?: string;
  readonly country?: string;
}

/** A business as a registry describes it today. */
export interface RegistryRecord {
  /** The registry number, such as a Dutch KVK number. */
  readonly registrationNumber: string;
  readonly name: string;
  readonly address?: RegistryAddress;
  /** SBI (standard business classification) codes, main activity first. */
  readonly sbiCodes?: readonly string[];
  /** `closed` once the registry has dissolved or deregistered the business. */
  readonly status: "active" | "closed";
  /** The day the business closed, as `YYYY-MM-DD`. */
  readonly closedOn?: string;
}

/**
 * Looks a business up in a trade register. Versioned: a breaking change to this
 * contract ships a new `apiVersion`. A number the registry does not know
 * returns `undefined`; errors are `DbError`s (`unauthorized`, `rate_limited`
 * with `retryAfter`, `network`). Adapters live outside this package.
 */
export interface BusinessRegistryPort {
  readonly apiVersion: 1;
  /** The name of the registry, such as `kvk`. */
  readonly name: string;
  lookup(input: {
    readonly registrationNumber: string;
    readonly signal?: AbortSignal;
  }): AsyncResultType<RegistryRecord | undefined>;
}

/** One field that differs between the stored record and the registry's. */
export interface RegistryChange {
  /**
   * `name`, `address.street`, `address.postalCode`, `address.city`,
   * `address.country`, `sbiCodes` or `status`.
   */
  readonly field: string;
  readonly before: string | undefined;
  readonly after: string | undefined;
}

/** What a refresh found. */
export interface RegistryRefresh {
  /** The registry's record, to store. */
  readonly record: RegistryRecord;
  /** The fields that changed; empty when nothing did. */
  readonly changes: readonly RegistryChange[];
  /** True when the registry says the business is closed, whatever it was before. */
  readonly closed: boolean;
  /** True when the business was open in `current` and is closed now. */
  readonly newlyClosed: boolean;
}

const ADDRESS_FIELDS = ["street", "postalCode", "city", "country"] as const;

/** The fields that differ between two records of a business. */
export function diffRegistryRecords(
  before: RegistryRecord | undefined,
  after: RegistryRecord,
): readonly RegistryChange[] {
  const changes: RegistryChange[] = [];

  const add = (
    field: string,
    from: string | undefined,
    to: string | undefined,
  ): void => {
    if (from !== to) {
      changes.push({ field, before: from, after: to });
    }
  };

  add("name", before?.name, after.name);

  for (const key of ADDRESS_FIELDS) {
    add(`address.${key}`, before?.address?.[key], after.address?.[key]);
  }

  add(
    "sbiCodes",
    before?.sbiCodes?.join(","),
    after.sbiCodes === undefined ? undefined : after.sbiCodes.join(","),
  );
  add("status", before?.status, after.status);

  return changes;
}

/**
 * Asks the registry for the business and compares it with the stored record
 * (`current`). Returns the new record, the diff and whether the business
 * closed. The caller stores the record; nothing is written here. A number the
 * registry does not know is a `not_found` error.
 */
export function refreshBusinessRegistry(input: {
  readonly port: BusinessRegistryPort;
  readonly registrationNumber: string;
  readonly current?: RegistryRecord;
  readonly signal?: AbortSignal;
}): AsyncResultType<RegistryRefresh> {
  const port = portOf(
    `business registry "${input.port.name}"`,
    "business registry",
    input.port,
  );

  return AsyncResult.from(async () => {
    const found = await port.lookup({
      registrationNumber: input.registrationNumber,
      ...(input.signal === undefined ? {} : { signal: input.signal }),
    });

    if (!found.ok) {
      return found;
    }

    if (found.data === undefined) {
      return err(
        dbError(
          "not_found",
          `The ${port.name} registry has no business ${input.registrationNumber}`,
        ),
      );
    }

    const record = found.data;

    return ok({
      record,
      changes: diffRegistryRecords(input.current, record),
      closed: record.status === "closed",
      newlyClosed:
        record.status === "closed" && input.current?.status !== "closed",
    });
  });
}

/** A credit score at a point in time. Higher is better. */
export interface CreditScore {
  readonly registrationNumber: string;
  readonly score: number;
  /** When the agency scored the business, as an ISO instant. */
  readonly scoredAt: string;
}

/**
 * Looks up the credit score of a business. Versioned like the registry port; an
 * unknown business returns `undefined`. Adapters live outside this package.
 */
export interface CreditScorePort {
  readonly apiVersion: 1;
  readonly name: string;
  score(input: {
    readonly registrationNumber: string;
    readonly signal?: AbortSignal;
  }): AsyncResultType<CreditScore | undefined>;
}

/** What the notifier is told when a score drops by the threshold or more. */
export interface CreditScoreAlert {
  readonly registrationNumber: string;
  readonly previous: number;
  readonly current: number;
  /** `previous - current`, always at least the threshold. */
  readonly drop: number;
  readonly scoredAt: string;
}

/** Delivers an alert, for example as a notification to the account owner. */
export interface CreditScoreNotifier {
  notify(alert: CreditScoreAlert): AsyncResultType<void>;
}

/** What one monitoring check found. */
export interface CreditScoreCheck {
  readonly score: CreditScore;
  /** The score to compare with next time: this one. */
  readonly next: number;
  /** Set when the score dropped by the threshold or more and the alert went out. */
  readonly alert?: CreditScoreAlert;
}

/**
 * Checks a business's credit score and notifies when it fell by `threshold`
 * points or more since `previous`. Without `previous` it only reports the
 * score. A failed notification is an error, so the caller does not store the
 * new score and the next check raises the alert again.
 */
export function monitorCreditScore(input: {
  readonly port: CreditScorePort;
  readonly notifier: CreditScoreNotifier;
  readonly registrationNumber: string;
  /** The lowest drop that raises an alert, in score points. At least 1. */
  readonly threshold: number;
  readonly previous?: number;
  readonly signal?: AbortSignal;
}): AsyncResultType<CreditScoreCheck> {
  const port = portOf(
    `credit score "${input.port.name}"`,
    "credit score",
    input.port,
  );

  if (!Number.isFinite(input.threshold) || input.threshold < 1) {
    return AsyncResult.err(
      dbError("validation", "The credit score threshold is at least 1", {
        issues: [{ message: "Must be at least 1", path: ["threshold"] }],
      }),
    );
  }

  return AsyncResult.from(async () => {
    const found = await port.score({
      registrationNumber: input.registrationNumber,
      ...(input.signal === undefined ? {} : { signal: input.signal }),
    });

    if (!found.ok) {
      return found;
    }

    if (found.data === undefined) {
      return err(
        dbError(
          "not_found",
          `The ${port.name} agency has no score for ${input.registrationNumber}`,
        ),
      );
    }

    const score = found.data;

    const drop =
      input.previous === undefined ? 0 : input.previous - score.score;

    if (input.previous === undefined || drop < input.threshold) {
      return ok({ score, next: score.score });
    }

    const alert: CreditScoreAlert = {
      registrationNumber: input.registrationNumber,
      previous: input.previous,
      current: score.score,
      drop,
      scoredAt: score.scoredAt,
    };

    const sent: Result<void> = await input.notifier.notify(alert);

    return sent.ok ? ok({ score, next: score.score, alert }) : sent;
  });
}

/** A registry in memory, for tests. `set` changes what the next lookup returns. */
export interface FakeBusinessRegistry extends BusinessRegistryPort {
  set(record: RegistryRecord): void;
  /** The registration numbers looked up, in order. */
  readonly lookups: readonly string[];
}

/** An in-memory `BusinessRegistryPort` that holds the given records. */
export function createFakeBusinessRegistry(
  records: readonly RegistryRecord[] = [],
  name = "fake",
): FakeBusinessRegistry {
  const held = new Map(records.map((each) => [each.registrationNumber, each]));
  const lookups: string[] = [];

  return {
    apiVersion: 1,
    name,
    lookups,
    set: (record) => {
      held.set(record.registrationNumber, record);
    },
    lookup: ({ registrationNumber }) => {
      lookups.push(registrationNumber);

      return AsyncResult.ok(held.get(registrationNumber));
    },
  };
}

/** Credit scores in memory, for tests. `set` changes the next score. */
export interface FakeCreditScores extends CreditScorePort {
  set(input: {
    readonly registrationNumber: string;
    readonly score: number;
    readonly scoredAt?: string;
  }): void;
}

/** An in-memory `CreditScorePort`. */
export function createFakeCreditScores(
  scores: Readonly<Record<string, number>> = {},
  name = "fake",
): FakeCreditScores {
  const held = new Map<string, CreditScore>(
    Object.entries(scores).map(([registrationNumber, score]) => [
      registrationNumber,
      { registrationNumber, score, scoredAt: "1970-01-01T00:00:00Z" },
    ]),
  );

  return {
    apiVersion: 1,
    name,
    set: ({ registrationNumber, score, scoredAt = "1970-01-01T00:00:00Z" }) => {
      held.set(registrationNumber, { registrationNumber, score, scoredAt });
    },
    score: ({ registrationNumber }) =>
      AsyncResult.ok(held.get(registrationNumber)),
  };
}

/** A notifier that keeps the alerts it was given, for tests. */
export interface FakeCreditScoreNotifier extends CreditScoreNotifier {
  readonly alerts: readonly CreditScoreAlert[];
}

/** An in-memory `CreditScoreNotifier`. */
export function createFakeCreditScoreNotifier(): FakeCreditScoreNotifier {
  const alerts: CreditScoreAlert[] = [];

  return {
    alerts,
    notify: (alert) => {
      alerts.push(alert);

      return AsyncResult.ok(undefined);
    },
  };
}
