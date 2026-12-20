/**
 * React Native / Hermes fallback for optional peer loading: Hermes rejects
 * dynamic import expressions at bytecode compile time, and native bundles
 * resolve modules statically.
 */
export function importOptionalPeer(_specifier: string): Promise<unknown> {
  return Promise.resolve(undefined);
}
