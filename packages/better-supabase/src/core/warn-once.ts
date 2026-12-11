/**
 * The warnings already printed in this process, by key. Runtimes and servers
 * built per request warn about a missing setup step only once.
 */
const printed = new Set<string>();

/** Prints `message` with `console.warn` the first time `key` is seen. */
export function warnOnce(key: string, message: string): void {
  if (printed.has(key)) {
    return;
  }

  printed.add(key);
  console.warn(message);
}
