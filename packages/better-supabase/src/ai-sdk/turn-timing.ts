/** Phases of an AI chat turn whose duration `onTurnTiming` observes. */
export type TurnTimingPhase = "prepare" | "claim" | "save" | "release";

/** One timing observation emitted by `createAssistant` or `runTurnStep`. */
export interface TurnTimingEvent {
  readonly phase: TurnTimingPhase;
  readonly durationMs: number;
  readonly ok: boolean;
  readonly chatId?: string;
  readonly streamId?: string;
  readonly runId?: string;
  readonly engine?: string;
}

/** Observer called after a turn storage phase finishes; throws are ignored. */
export type TurnTimingHook = (event: TurnTimingEvent) => void;

export function emitTurnTiming(
  hook: TurnTimingHook | undefined,
  event: TurnTimingEvent,
): void {
  if (hook === undefined) {
    return;
  }

  try {
    hook(event);
  } catch {
    // Timing hooks only observe and can never change a turn result.
  }
}

export function roundTimingMs(durationMs: number): number {
  return Math.max(0, Math.round(durationMs * 100) / 100);
}
