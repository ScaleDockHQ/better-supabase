/**
 * Whether the caller passed `--no-<name>`. citty strips the `no-` prefix while
 * it parses, so `--no-seed` arrives as `seed: false`, never under the `no-seed`
 * key the command declares for its help text. A programmatic caller that sets
 * `no-<name>: true` directly counts too.
 */
export function negatedFlag(
  args: Readonly<Record<string, unknown>>,
  name: string,
): boolean {
  return args[`no-${name}`] === true || args[name] === false;
}
