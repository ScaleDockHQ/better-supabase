import * as fc from "fast-check";

/**
 * The seed every property test runs with, so a CI run repeats the local one and
 * a failure names a case that replays. To search past it, pass another `seed`
 * (and a larger `numRuns`) to `assertProperty` while you work; commit the fixed
 * seed.
 */
export const PROPERTY_SEED = 20_261_214;

/**
 * Runs per property: enough to reach the edge cases, fast enough for the unit
 * suite.
 */
export const PROPERTY_RUNS = 300;

/**
 * `fc.assert` with the fixed seed and run count. A failure throws with the
 * shrunk counterexample, the seed and the path to replay it.
 */
export function assertProperty<Ts>(
  property: fc.IProperty<Ts>,
  parameters: fc.Parameters<Ts> = {},
): void {
  fc.assert(property, {
    seed: PROPERTY_SEED,
    numRuns: PROPERTY_RUNS,
    ...parameters,
  });
}

/** `assertProperty` for an async property. */
export async function assertAsyncProperty<Ts>(
  property: fc.IAsyncProperty<Ts>,
  parameters: fc.Parameters<Ts> = {},
): Promise<void> {
  await fc.assert(property, {
    seed: PROPERTY_SEED,
    numRuns: PROPERTY_RUNS,
    ...parameters,
  });
}
