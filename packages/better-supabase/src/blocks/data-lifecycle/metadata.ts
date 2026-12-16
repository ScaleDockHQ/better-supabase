import type {
  FieldSpec,
  JsonSchema,
  ScalarKind,
} from "../../core/table-json-schema.ts";

import { tableJsonSchema } from "../../core/table-json-schema.ts";
import { nowInstant } from "../../core/temporal.ts";
import { isRecord, optionalText, stringsOf } from "../shared.ts";

/**
 * What the exporter writes next to the files so another service can read them
 * without asking: `catalog.jsonld` (DCAT 3) lists every file, CSV files get
 * `csv-metadata.json` (CSV on the Web) and NDJSON files a JSON Schema each.
 */
export interface ExportMetadataOptions {
  /** The title of the catalog. Default `Data export`. */
  readonly title?: string;
  /** Who hands the data out, such as the company that runs the app. */
  readonly publisher?: { readonly name: string; readonly url?: string };
  /** The URL of the license or terms the data is handed out under. */
  readonly license?: string;
  /**
   * A sentence about a table, or about one of its columns, such as its unit.
   * Database comments are not exported, because they can hold internal notes.
   */
  readonly describe?: (subject: {
    /** `schema.table`, as the file is named. */
    readonly table: string;
    readonly column?: string;
  }) => string | undefined;
  /**
   * The URL your app serves the JSON Schemas at, for their `$id`. Without it a
   * schema has no `$id` and is known by its file name only.
   */
  readonly schemaBaseUrl?: string;
}

interface ExportedColumn {
  readonly name: string;
  /** The Postgres type, `undefined` when only the name is known. */
  readonly type: string | undefined;
  readonly nullable: boolean;
  readonly values: readonly string[];
}

/** A table as `data_export_columns` describes it. */
export interface ExportedTable {
  readonly name: string;
  readonly columns: readonly ExportedColumn[];
  readonly keyColumns: readonly string[];
  readonly references: readonly {
    readonly table: string;
    readonly columns: readonly string[];
    readonly targetColumns: readonly string[];
  }[];
}

/** A data file the exporter wrote. */
export interface ExportedFile {
  readonly path: string;
  readonly bytes: number;
  readonly rows: number;
  readonly table: ExportedTable;
}

/** A metadata file to store next to them. */
export interface MetadataFile {
  readonly name: string;
  readonly contentType: string;
  readonly content: unknown;
}

const JSON_SCHEMA = "https://json-schema.org/draft/2020-12/schema";
const CSVW = "http://www.w3.org/ns/csvw";
const CSV_METADATA = "csv-metadata.json";

const UUID =
  "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$";

const fileName = (path: string): string =>
  path.slice(path.lastIndexOf("/") + 1);

const listOf = (value: unknown): readonly Record<string, unknown>[] =>
  Array.isArray(value) ? value.filter((entry) => isRecord(entry)) : [];

/** Reads the answer of `data_export_columns`, by table. */
export function exportedTables(
  value: unknown,
): ReadonlyMap<string, ExportedTable> {
  const tables = listOf(value).map((row): ExportedTable => ({
    name: optionalText(row["name"]) ?? "",
    columns: listOf(row["columns"]).map((column) => ({
      name: optionalText(column["name"]) ?? "",
      type: optionalText(column["type"]),
      nullable: column["nullable"] !== false,
      values: stringsOf(column["values"]),
    })),
    keyColumns: stringsOf(row["keyColumns"]),
    references: listOf(row["references"]).map((reference) => ({
      table: optionalText(reference["table"]) ?? "",
      columns: stringsOf(reference["columns"]),
      targetColumns: stringsOf(reference["targetColumns"]),
    })),
  }));

  return new Map(tables.map((table) => [table.name, table]));
}

/** A table the database can't describe: the names its rows have, no types. */
export const tableOfNames = (
  name: string,
  columns: readonly string[],
): ExportedTable => ({
  name,
  columns: columns.map((column) => ({
    name: column,
    type: undefined,
    nullable: true,
    values: [],
  })),
  keyColumns: [],
  references: [],
});

/** The scalar a column holds in the exported JSON. */
function scalarOf(type: string, values: readonly string[]): ScalarKind {
  if (values.length > 0) {
    return { kind: "enum", values };
  }

  switch (type) {
    case "uuid": {
      return { kind: "uuid" };
    }

    case "smallint":
    case "integer":
    case "bigint": {
      return { kind: "integer" };
    }

    case "numeric":
    case "real":
    case "double precision": {
      return { kind: "number" };
    }

    case "boolean": {
      return { kind: "boolean" };
    }

    case "timestamp with time zone": {
      return { kind: "datetime" };
    }

    case "timestamp without time zone": {
      return { kind: "plainDateTime" };
    }

    case "date": {
      return { kind: "date" };
    }

    case "text":
    case "character varying":
    case "character":
    case "citext":
    case "extensions.citext":
    case "name":
    case "inet":
    case "cidr":
    case "interval":
    case "bytea":
    case "time without time zone":
    case "time with time zone": {
      return { kind: "string" };
    }

    default: {
      return { kind: "unknown" };
    }
  }
}

const fieldOf = (
  column: ExportedColumn,
  description: string | undefined,
): FieldSpec => {
  const type = column.type ?? "";
  const array = type.endsWith("[]");

  return {
    ...scalarOf(array ? type.slice(0, -2) : type, column.values),
    nullable: column.nullable,
    ...(array ? { array } : {}),
    ...(description === undefined ? {} : { description }),
  };
};

/** The foreign keys whose both ends are described. */
function relationsOf(
  table: ExportedTable,
  files: ReadonlyMap<string, ExportedFile>,
): ExportedTable["references"] {
  const has = (held: ExportedTable, names: readonly string[]): boolean =>
    names.every((name) => held.columns.some((column) => column.name === name));

  return table.references.filter((reference) => {
    const target = files.get(reference.table)?.table;

    return (
      target !== undefined &&
      has(table, reference.columns) &&
      has(target, reference.targetColumns)
    );
  });
}

/** The primary key, when every column of it is exported. */
const keyOf = (table: ExportedTable): readonly string[] =>
  table.keyColumns.every((key) =>
    table.columns.some((column) => column.name === key),
  )
    ? table.keyColumns
    : [];

function jsonSchemaOf(
  table: ExportedTable,
  files: ReadonlyMap<string, ExportedFile>,
  options: ExportMetadataOptions,
): JsonSchema {
  const description = options.describe?.({ table: table.name });
  const key = keyOf(table);
  const relations = relationsOf(table, files);

  return {
    $schema: JSON_SCHEMA,
    ...(options.schemaBaseUrl === undefined
      ? {}
      : {
          $id: new URL(`${table.name}.schema.json`, options.schemaBaseUrl).href,
        }),
    ...tableJsonSchema({
      title: table.name,
      ...(description === undefined ? {} : { description }),
      fields: Object.fromEntries(
        table.columns.map((column) => [
          column.name,
          fieldOf(
            column,
            options.describe?.({ table: table.name, column: column.name }),
          ),
        ]),
      ),
    }),
    // JSON Schema has no keys between documents; readers ignore `x-` keywords.
    ...(key.length === 0 ? {} : { "x-primaryKey": key }),
    ...(relations.length === 0
      ? {}
      : {
          "x-foreignKeys": relations.map((relation) => ({
            columns: relation.columns,
            table: relation.table,
            targetColumns: relation.targetColumns,
          })),
        }),
  };
}

const escaped = (text: string): string =>
  text.replaceAll(/[\\^$.*+?()[\]{}|]/g, String.raw`\$&`);

/** The CSVW datatype of a cell, `undefined` for one with any text in it. */
function datatypeOf(column: ExportedColumn): unknown {
  const type = column.type ?? "";

  if (type.endsWith("[]")) {
    return "json";
  }

  if (column.values.length > 0) {
    return {
      base: "string",
      format: `^(${column.values.map((value) => escaped(value)).join("|")})$`,
    };
  }

  switch (type) {
    case "uuid": {
      return { base: "string", format: UUID };
    }

    case "smallint": {
      return "short";
    }

    case "integer": {
      return "int";
    }

    case "bigint": {
      return "long";
    }

    case "numeric": {
      return "decimal";
    }

    case "real":
    case "double precision": {
      return "double";
    }

    case "boolean": {
      return "boolean";
    }

    case "timestamp with time zone": {
      return "dateTimeStamp";
    }

    case "timestamp without time zone": {
      return "datetime";
    }

    case "date": {
      return "date";
    }

    case "time without time zone": {
      return "time";
    }

    case "json":
    case "jsonb": {
      return "json";
    }

    default: {
      return undefined;
    }
  }
}

/** A column name as a URI template variable, which CSVW asks for. */
const csvName = (column: string): string =>
  encodeURIComponent(column)
    .replaceAll(
      /[!'()*~-]/g,
      (char) => `%${(char.codePointAt(0) ?? 0).toString(16)}`,
    )
    .replace(/^_/, "%5F");

function csvTableOf(
  file: ExportedFile,
  files: ReadonlyMap<string, ExportedFile>,
  options: ExportMetadataOptions,
): Record<string, unknown> {
  const { table } = file;
  const description = options.describe?.({ table: table.name });
  const key = keyOf(table);
  const relations = relationsOf(table, files);

  return {
    url: encodeURIComponent(fileName(file.path)),
    "dc:title": table.name,
    ...(description === undefined ? {} : { "dc:description": description }),
    tableSchema: {
      columns: table.columns.map((column) => {
        const datatype = datatypeOf(column);

        const about = options.describe?.({
          table: table.name,
          column: column.name,
        });

        return {
          name: csvName(column.name),
          titles: column.name,
          ...(about === undefined ? {} : { "dc:description": about }),
          ...(datatype === undefined ? {} : { datatype }),
          // Empty text and null are both an empty cell, so a text column that
          // is never null can still have empty cells.
          ...(column.nullable || datatype === undefined
            ? {}
            : { required: true }),
        };
      }),
      ...(key.length === 0 ? {} : { primaryKey: key.map(csvName) }),
      ...(relations.length === 0
        ? {}
        : {
            foreignKeys: relations.map((relation) => ({
              columnReference: relation.columns.map(csvName),
              reference: {
                resource: encodeURIComponent(
                  fileName(files.get(relation.table)?.path ?? ""),
                ),
                columnReference: relation.targetColumns.map(csvName),
              },
            })),
          }),
    },
  };
}

/** The metadata files for an export's data files. */
export function exportMetadata(input: {
  readonly exportId: string;
  readonly csv: boolean;
  readonly files: readonly ExportedFile[];
  readonly options: ExportMetadataOptions;
}): readonly MetadataFile[] {
  const { exportId, csv, options } = input;

  // A CSVW table has at least one column and one row. A JSON Schema that only
  // repeats the names the rows have says nothing.
  const described = input.files.filter(({ table, rows }) =>
    csv
      ? rows > 0 && table.columns.length > 0
      : table.columns.some((column) => column.type !== undefined),
  );

  const files = new Map(described.map((file) => [file.table.name, file]));
  const id = `urn:uuid:${exportId}`;

  const schemaName = (table: string): string =>
    csv ? CSV_METADATA : `${table}.schema.json`;

  const catalog = {
    "@context": {
      dcat: "http://www.w3.org/ns/dcat#",
      dcterms: "http://purl.org/dc/terms/",
      foaf: "http://xmlns.com/foaf/0.1/",
      xsd: "http://www.w3.org/2001/XMLSchema#",
    },
    "@id": id,
    "@type": "dcat:Catalog",
    "dcterms:title": options.title ?? "Data export",
    "dcterms:issued": {
      "@type": "xsd:dateTime",
      "@value": nowInstant().toString(),
    },
    ...(options.publisher === undefined
      ? {}
      : {
          "dcterms:publisher": {
            ...(options.publisher.url === undefined
              ? {}
              : { "@id": options.publisher.url }),
            "@type": "foaf:Agent",
            "foaf:name": options.publisher.name,
          },
        }),
    "dcat:dataset": input.files.map((file) => {
      const name = fileName(file.path);
      const description = options.describe?.({ table: file.table.name });

      return {
        "@id": `${id}#${encodeURIComponent(file.table.name)}`,
        "@type": "dcat:Dataset",
        "dcterms:title": file.table.name,
        ...(description === undefined
          ? {}
          : { "dcterms:description": description }),
        "dcat:distribution": {
          "@type": "dcat:Distribution",
          "dcterms:title": name,
          // Relative to this file: the files of an export belong in one folder.
          "dcat:downloadURL": { "@id": encodeURIComponent(name) },
          // NDJSON has no registered media type to link to.
          ...(csv
            ? {
                "dcat:mediaType": {
                  "@id":
                    "https://www.iana.org/assignments/media-types/text/csv",
                },
              }
            : {
                "dcterms:format": {
                  "@type": "dcterms:MediaTypeOrExtent",
                  "dcterms:title": "application/x-ndjson",
                },
              }),
          "dcat:byteSize": {
            "@type": "xsd:nonNegativeInteger",
            "@value": String(file.bytes),
          },
          ...(described.includes(file)
            ? {
                "dcterms:conformsTo": {
                  "@id": encodeURIComponent(schemaName(file.table.name)),
                },
              }
            : {}),
          ...(options.license === undefined
            ? {}
            : { "dcterms:license": { "@id": options.license } }),
        },
      };
    }),
  };

  return [
    {
      name: "catalog.jsonld",
      contentType: "application/ld+json",
      content: catalog,
    },
    ...(csv
      ? described.length === 0
        ? []
        : [
            {
              name: CSV_METADATA,
              contentType: "application/csvm+json",
              content: {
                "@context": CSVW,
                tables: described.map((file) =>
                  csvTableOf(file, files, options),
                ),
              },
            },
          ]
      : described.map((file) => ({
          name: schemaName(file.table.name),
          contentType: "application/schema+json",
          content: jsonSchemaOf(file.table, files, options),
        }))),
  ];
}
