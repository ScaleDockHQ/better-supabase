/**
 * Orders strings by UTF-16 code unit, the order `Array.prototype.sort` uses.
 * Unlike `localeCompare`, the result does not depend on the machine's locale,
 * so generated files and reports are byte-identical everywhere.
 */
export const byCodePoint = (a: string, b: string): number =>
  a < b ? -1 : a > b ? 1 : 0;

const CHUNKS = /\d+|\D+/g;

/**
 * Orders strings as Oxfmt orders imports and their specifiers: digit runs by
 * value (`v9` before `v10`) and letters without their case, by code unit in
 * every locale. Equal strings fall back to `byCodePoint`.
 */
export const byNaturalOrder = (a: string, b: string): number => {
  const left = a.toLowerCase().match(CHUNKS) ?? [];
  const right = b.toLowerCase().match(CHUNKS) ?? [];

  for (const [index, part] of left.entries()) {
    const other = right[index];

    if (other === undefined) {
      return 1;
    }

    const byValue = Number(part) - Number(other);
    const order = Number.isNaN(byValue) ? byCodePoint(part, other) : byValue;

    if (order !== 0) {
      return order;
    }
  }

  return left.length < right.length ? -1 : byCodePoint(a, b);
};
