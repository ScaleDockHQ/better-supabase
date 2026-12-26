import { expectTypeOf, test } from "vitest";

import type { DbErrorKind } from "../../src/core/errors.ts";
import type {
  DbErrorCode,
  ErrorEnvelope,
} from "../../src/error-envelope/index.ts";

import { dbError } from "../../src/core/errors.ts";
import { toErrorEnvelope } from "../../src/error-envelope/index.ts";

test("types the code as the union of the dotted kinds", () => {
  const envelope = toErrorEnvelope(dbError("conflict", "Taken"));

  expectTypeOf(envelope).toEqualTypeOf<ErrorEnvelope<DbErrorCode>>();
  expectTypeOf<"DB.NOT_FOUND">().toExtend<DbErrorCode>();
  expectTypeOf<"DB.CONFIG_NOT_FOUND">().not.toExtend<DbErrorCode>();
  expectTypeOf<
    DbErrorCode extends `DB.${infer Kind}` ? Lowercase<Kind> : never
  >().toEqualTypeOf<DbErrorKind>();
});
