import { expectTypeOf, test } from "vitest";

import type { DbErrorKind } from "../../src/core/errors.ts";
import type { DbErrorCode, SerializedError } from "../../src/errors/index.ts";

import { dbError } from "../../src/core/errors.ts";
import { serializeError } from "../../src/errors/index.ts";

test("types the code as the union of the dotted kinds", () => {
  const serialized = serializeError(dbError("conflict", "Taken"));

  expectTypeOf(serialized).toEqualTypeOf<SerializedError<DbErrorCode>>();
  expectTypeOf<"DB.NOT_FOUND">().toExtend<DbErrorCode>();
  expectTypeOf<"DB.CONFIG_NOT_FOUND">().not.toExtend<DbErrorCode>();
  expectTypeOf<
    DbErrorCode extends `DB.${infer Kind}` ? Lowercase<Kind> : never
  >().toEqualTypeOf<DbErrorKind>();
});
