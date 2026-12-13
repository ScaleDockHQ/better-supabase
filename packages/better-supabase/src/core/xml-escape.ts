const ENTITIES: Readonly<Record<string, string>> = {
  "&": "&amp;",
  "<": "&lt;",
  ">": "&gt;",
  '"': "&quot;",
  "'": "&apos;",
};

const SPECIAL = /[&<>"']/g;

/**
 * The XML 1.0 `Char` production: tab, line feed, carriage return, and U+0020 to
 * U+D7FF, U+E000 to U+FFFD and U+10000 up. It leaves out the other C0 controls,
 * a lone surrogate (a broken emoji) and U+FFFE and U+FFFF, even as character
 * references.
 */
const allowed = (character: string): boolean => {
  const code = character.codePointAt(0) ?? 0;

  return (
    code === 0x09 ||
    code === 0x0a ||
    code === 0x0d ||
    (code >= 0x20 && code <= 0xd7_ff) ||
    (code >= 0xe0_00 && code <= 0xff_fd) ||
    code >= 0x1_00_00
  );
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
