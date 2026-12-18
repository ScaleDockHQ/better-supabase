/**
 * Eve's schedule provider contract from `eve/schedules`, typed structurally so
 * the eve entry never imports eve.
 */

/** Eve's `ScheduleExpression`: a recurring cron or one local date and time. */
export type EveScheduleExpression =
  | {
      readonly type: "cron";
      readonly cron: string;
      readonly timezone?: string;
      readonly jitter?: number;
    }
  | {
      readonly type: "single";
      /** A `YYYY-MM-DDTHH:mm` local date and time in `timezone`. */
      readonly at: string;
      readonly timezone?: string;
    };

/** Eve's `ScheduleState`. */
export type EveScheduleState = "active" | "inactive" | "completed";

/** Eve's `ScheduleRecord`: what `get` and `list` return, without payload. */
export interface EveScheduleRecord {
  readonly displayName?: string;
  readonly createdAt: number;
  readonly expression: EveScheduleExpression;
  readonly name: string;
  readonly scheduleId: string;
  readonly state: EveScheduleState;
  readonly updatedAt: number;
}

/** Eve's `ScheduleOccurrence`: one firing of a schedule. */
export interface EveScheduleOccurrence {
  readonly executionId: string;
  readonly name: string;
  readonly scheduleId: string;
  readonly scheduledAt: string;
}

/**
 * Eve's `ScheduleProviderContext`, which addresses one collection and
 * namespace.
 */
export interface EveScheduleProviderContext {
  readonly abortSignal: AbortSignal;
  readonly collection: string;
  readonly namespace: string;
  readonly operationId: string;
  readonly target: {
    readonly key: string;
    readonly deliver?: (delivery: {
      readonly payload: unknown;
      readonly occurrence: EveScheduleOccurrence;
    }) => Promise<void>;
  };
}

/**
 * Eve's `ScheduleProvider` from `eve/schedules` (the
 * `eve/experimental/schedules` path still exports it). Typed structurally so
 * this entry never imports eve.
 */
export interface EveScheduleProvider {
  readonly kind: string;
  create<TPayload>(
    context: EveScheduleProviderContext,
    schedule: {
      readonly expression: EveScheduleExpression;
      readonly payload: TPayload;
      readonly name: string;
    },
  ): Promise<EveScheduleRecord>;
  list(
    context: EveScheduleProviderContext,
    query: { readonly cursor?: string; readonly limit?: number },
  ): Promise<{
    readonly cursor: string | null;
    readonly data: readonly EveScheduleRecord[];
  }>;
  get(
    context: EveScheduleProviderContext,
    name: string,
  ): Promise<EveScheduleRecord | null>;
  /** The payload eve stored with the schedule, or `null` when there is none. */
  getPayload(
    context: EveScheduleProviderContext,
    name: string,
  ): Promise<unknown>;
  update<TPayload>(
    context: EveScheduleProviderContext,
    name: string,
    patch: {
      readonly expression?: EveScheduleExpression;
      readonly payload?: TPayload;
    },
  ): Promise<EveScheduleRecord>;
  enable(
    context: EveScheduleProviderContext,
    name: string,
  ): Promise<EveScheduleRecord>;
  disable(
    context: EveScheduleProviderContext,
    name: string,
  ): Promise<EveScheduleRecord>;
  invoke(context: EveScheduleProviderContext, name: string): Promise<void>;
  delete(context: EveScheduleProviderContext, name: string): Promise<boolean>;
  /**
   * Throws when the expression can't run. eve calls it before it asks a person
   * to approve a create or a timing change.
   */
  validateExpression(expression: EveScheduleExpression): void;
}
