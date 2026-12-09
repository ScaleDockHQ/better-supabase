const ENTITIES: Readonly<Record<string, string>> = {
  "&": "&amp;",
  "<": "&lt;",
  ">": "&gt;",
  '"': "&quot;",
  "'": "&apos;",
};

const SPECIAL = /[&<>"']/g;

/**
 * XML 1.0 forbids C0 controls other than tab, line feed and carriage return,
 * even as character references.
 */
const allowed = (character: string): boolean => {
  const code = character.codePointAt(0) ?? 0;

  return code >= 0x20 || code === 0x09 || code === 0x0a || code === 0x0d;
};

/**
 * Escapes XML text and attribute values; characters XML 1.0 forbids are
 * dropped.
 */
export function escapeXml(value: string): string {
  let kept = "";

  for (const character of value) {
    if (allowed(character)) {
      kept += character;
    }
  }

  return kept.replaceAll(
    SPECIAL,
    (character) => ENTITIES[character] ?? character,
  );
}
