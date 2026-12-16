/**
 * Whether an event type matches a pattern: the type itself, `*` for every type,
 * `invoice.*` for every event of one record, or `*.status_changed` for one
 * event of every record, such as each state machine's.
 */
export function matchesEventType(pattern: string, type: string): boolean {
  return (
    pattern === "*" ||
    pattern === type ||
    (pattern.endsWith(".*") && type.startsWith(pattern.slice(0, -1))) ||
    (pattern.startsWith("*.") && type.endsWith(pattern.slice(1)))
  );
}
