import type { DbError } from "./errors.ts";
import type { Logger } from "./logger.ts";
import type { Result } from "./result.ts";
import type { StandardSchemaV1 } from "./standard.ts";

import { copyOf } from "./block-hooks.ts";
import { dbError, isDbError } from "./errors.ts";
import { consoleLogger } from "./logger.ts";
import { err, ok } from "./result.ts";
import { validate } from "./standard.ts";

/** Which hook of which operation a handler runs for. */
export interface OperationHookInfo {
  /** The block, as `createBlocks` names it. */
  readonly block: string;
  /** The multi-step operation, such as `checkout`. */
  readonly operation: string;
  /** The hook's name, such as `orderPlaced`. */
  readonly hook: string;
}

/** What a hook handler gets besides the data of its step. */
export interface OperationHookContext<X = Readonly<Record<string, unknown>>> {
  /**
   * The `additionalData` the caller passed to the operation, checked by the
   * block's `additionalData` schema when it has one. Empty when the caller
   * passed none.
   */
  readonly additionalData: X;
  readonly info: OperationHookInfo;
}

/** What a handler may return: nothing to continue, or a `DbError` to roll back. */
type HookOutcome = DbError | void;

/**
 * One hook handler. `run` sees a copy of the committed step's data, so it can't
 * change the result; the only way it affects the operation is to return a
 * `DbError` (or throw), which rolls the operation back through every
 * compensation registered so far, in reverse order. `compensate` undoes what
 * `run` did when a later step or hook fails; it doesn't run when `run` itself
 * failed, since `run` is expected to leave nothing behind.
 */
export interface OperationHook<D, X = Readonly<Record<string, unknown>>> {
  readonly run: (
    data: D,
    context: OperationHookContext<X>,
  ) => HookOutcome | Promise<HookOutcome>;
  readonly compensate?: (
    data: D,
    context: OperationHookContext<X>,
  ) => void | Promise<void>;
}

/** A hook as an app writes it: a function, or `{ run, compensate }`. */
export type OperationHookHandler<D, X = Readonly<Record<string, unknown>>> =
  | OperationHook<D, X>["run"]
  | OperationHook<D, X>;

/**
 * The hooks of one block's operations, keyed by hook name. `H` maps each name
 * to the data its handler receives, as the block's `...OperationHooks` type
 * declares it. An app passes it as the block's `operationHooks` option.
 */
export type OperationHooks<
  H extends object,
  X = Readonly<Record<string, unknown>>,
> = {
  /** Always 1; `defineOperationHooks` fills it in. */
  readonly apiVersion?: 1;
} & {
  readonly [K in keyof H]?: OperationHookHandler<H[K], X>;
};

/**
 * Fills in `apiVersion: 1`, so a hook set built for a newer contract fails
 * early.
 */
/*#__NO_SIDE_EFFECTS__*/
export function defineOperationHooks<H extends object, X>(
  hooks: Omit<OperationHooks<H, X>, "apiVersion"> & { readonly apiVersion?: 1 },
): OperationHooks<H, X> {
  // SAFETY: the spread keeps every handler, whose types are those of `H`.
  return { ...hooks, apiVersion: 1 } as OperationHooks<H, X>;
}

/** The settings an operation starts with. */
export interface StartOperationOptions<X> {
  readonly block: string;
  readonly operation: string;
  /** Receives the errors compensations throw. Default: `console`. */
  readonly logger?: Logger;
  /** The `additionalData` of the call, already checked. */
  readonly additionalData?: X;
}

/** One running multi-step operation: its hooks and its compensations. */
export interface Operation<
  H extends object,
  X = Readonly<Record<string, unknown>>,
> {
  /**
   * Registers what undoes the step that just committed. Call it before the
   * step's hook, so a hook that refuses also rolls the step back. Compensations
   * run in reverse order and never stop the others when one throws.
   */
  compensate(step: string, undo: () => unknown): void;
  /**
   * Runs the app's handler for hook `name` with a copy of `data`. `ok` when
   * there is no handler or it returned nothing; otherwise the operation has
   * rolled back and the result is the handler's error. A hook that throws is an
   * `unexpected` error.
   */
  hook<K extends keyof H & string>(
    name: K,
    data: H[K],
  ): Promise<Result<undefined>>;
  /** Rolls back every registered compensation, then resolves to `error`. */
  fail(error: DbError): Promise<Result<never>>;
  /** The call's `additionalData`. */
  readonly additionalData: X;
}

const EMPTY: Readonly<Record<string, unknown>> = Object.freeze({});

function handlerOf<D, X>(
  handler: OperationHookHandler<D, X> | undefined,
): OperationHook<D, X> | undefined {
  if (handler === undefined) {
    return undefined;
  }

  return typeof handler === "function" ? { run: handler } : handler;
}

/**
 * Starts a multi-step operation of a block. The block runs its own steps and
 * calls `compensate` after each one that has an undo, then `hook` at each named
 * point; when a hook refuses, or the block calls `fail`, every registered
 * compensation runs in reverse order (ADR 1382).
 *
 * Hooks never change a committed result (invariant 5): they get a copy, and a
 * refusal rolls the operation back instead of editing it. Run each step as a
 * Workflow SDK step to make the compensations durable.
 */
export function startOperation<
  H extends object,
  X = Readonly<Record<string, unknown>>,
>(
  hooks: OperationHooks<H, X> | undefined,
  options: StartOperationOptions<X>,
): Operation<H, X> {
  const version: unknown = hooks?.apiVersion;

  if (version !== undefined && version !== 1) {
    throw new TypeError(
      `better-supabase: ${options.block}.${options.operation} operation hooks target API ${String(version)}; this better-supabase supports 1`,
    );
  }

  const logger = options.logger ?? consoleLogger;
  const undo: { readonly step: string; readonly run: () => unknown }[] = [];

  // SAFETY: without additionalData the handlers get an empty record, which is
  // the default X.
  const additionalData = (options.additionalData ?? EMPTY) as X;

  const rollback = async (): Promise<void> => {
    for (const entry of undo.splice(0).toReversed()) {
      try {
        await entry.run();
      } catch (cause) {
        logger.error(
          `${options.block}.${options.operation} compensation for ${entry.step} threw`,
          { cause },
        );
      }
    }
  };

  const fail = async (error: DbError): Promise<Result<never>> => {
    await rollback();

    return err(error);
  };

  return {
    additionalData,
    compensate: (step, run) => {
      undo.push({ step, run });
    },
    fail,
    hook: async (name, data) => {
      // SAFETY: the key is a hook name, and the value of each is a handler for
      // that hook's data.
      const handler = handlerOf(
        (hooks as Readonly<Record<string, unknown>> | undefined)?.[name] as
          | OperationHookHandler<H[typeof name], X>
          | undefined,
      );

      if (handler === undefined) {
        return ok(undefined);
      }

      const context: OperationHookContext<X> = {
        additionalData,
        info: {
          block: options.block,
          operation: options.operation,
          hook: name,
        },
      };

      // SAFETY: copyOf keeps the shape of the value it copies.
      const seen = copyOf(data) as H[typeof name];

      let outcome: HookOutcome;

      try {
        outcome = await handler.run(seen, context);
      } catch (cause) {
        return fail(
          dbError(
            "unexpected",
            `${options.block}.${options.operation} hook ${name} threw`,
            {
              hint: "OPERATION_HOOK_THREW",
              details: cause instanceof Error ? cause.message : String(cause),
            },
          ),
        );
      }

      if (isDbError(outcome)) {
        return fail(outcome);
      }

      const { compensate } = handler;

      if (compensate !== undefined) {
        undo.push({
          step: `hook ${name}`,
          run: () =>
            // SAFETY: copyOf keeps the shape of the value it copies.
            compensate(copyOf(data) as H[typeof name], context),
        });
      }

      return ok(undefined);
    },
  };
}

/**
 * Checks the `additionalData` of a call against the block's schema. Without a
 * schema the data passes as given, and a call without data passes an empty
 * record.
 */
export async function additionalDataOf<X>(
  schema: StandardSchemaV1<unknown, X> | undefined,
  value: unknown,
): Promise<Result<X | undefined>> {
  if (schema === undefined) {
    // SAFETY: without a schema X is the default record type.
    return ok(value as X | undefined);
  }

  const checked = await validate(schema, value ?? {}, "additionalData");

  return checked.ok ? ok(checked.data) : checked;
}
