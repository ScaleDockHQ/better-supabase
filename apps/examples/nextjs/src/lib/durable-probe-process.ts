import "server-only";

const PROCESS = Symbol.for("bsb.durable-probe.process");

/** One id per server process; never an env var, which would join the key. */
export function processId(): string {
  // SAFETY: PROCESS is a registered symbol only this module writes.
  const scope = globalThis as { [PROCESS]?: string };

  scope[PROCESS] ??= crypto.randomUUID();

  return scope[PROCESS];
}
