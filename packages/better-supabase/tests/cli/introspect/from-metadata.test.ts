import { describe, expect, it } from "vitest";

import type { GeneratorMetadata } from "../../../src/cli/introspect/typegen.ts";

import { parseSnapshot } from "../../../src/cli/commands/snapshot.ts";
import { fromMetadata } from "../../../src/cli/introspect/from-metadata.ts";
import { MetadataRejectedError } from "../../../src/cli/introspect/typegen.ts";
import { snapshotFixture } from "../fixtures/library.ts";

const { generator } = await parseSnapshot(snapshotFixture);

describe(fromMetadata, () => {
  it("builds a snapshot with stable ids from the document", () => {
    const first = fromMetadata(generator);

    expect(fromMetadata(generator)).toStrictEqual(first);
    expect(first.generator.tables).toHaveLength(generator.tables.length);
  });

  it("refuses a column of a table the document does not contain", () => {
    const dangling: GeneratorMetadata = {
      ...generator,
      version: 1,
      columns: generator.columns.map((column, index) =>
        index === 0 ? { ...column, table_id: 999_999_999 } : column,
      ),
    };

    expect(() => fromMetadata(dangling)).toThrow(
      expect.objectContaining({
        name: "MetadataRejectedError",
        version: 1,
        message: expect.stringContaining("999999999"),
      }),
    );
    expect(() => fromMetadata(dangling)).toThrow(MetadataRejectedError);
  });

  it("passes any other failure through unchanged", () => {
    // SAFETY: a document the type forbids, to reach a failure that is not a rejection.
    const broken = {
      ...generator,
      tables: null,
    } as unknown as GeneratorMetadata;

    expect(() => fromMetadata(broken)).toThrow(TypeError);
  });
});
