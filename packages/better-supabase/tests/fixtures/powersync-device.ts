import type { SQLInputValue } from "node:sqlite";

import { DatabaseSync } from "node:sqlite";

import type {
  CrudEntryLike,
  CrudQueueLike,
} from "../../src/powersync/index.ts";

type Row = Record<string, unknown>;

/**
 * A PowerSync database double over `node:sqlite`. Like PowerSync, it records
 * every local write in a CRUD queue with triggers (a `PATCH` carries the
 * changed columns and the row before it, as `trackPreviousValues` does), and a
 * download from the service writes rows without queueing them.
 */
export function createDevice(ddl: readonly string[]): {
  readonly sqlite: DatabaseSync;
  readonly queue: CrudQueueLike;
  /** Writes rows the sync service streamed, without queueing them. */
  download(table: string, rows: readonly Row[]): void;
  /** Runs a local write, as the app does through PowerSync. */
  run(sql: string, ...parameters: SQLInputValue[]): void;
  all(sql: string, ...parameters: SQLInputValue[]): Row[];
  /** The queued changes, oldest first. */
  pending(): number;
} {
  const sqlite = new DatabaseSync(":memory:");

  sqlite.exec(`
    create table ps_state (downloading integer not null);
    insert into ps_state values (0);
    create table ps_crud (
      seq integer primary key autoincrement,
      op text not null,
      tbl text not null,
      row_id text not null,
      data text,
      old text
    );
  `);

  for (const statement of ddl) {
    sqlite.exec(statement);
  }

  const tables = sqlite
    .prepare(
      "select name from sqlite_master where type = 'table' and name not like 'ps_%' and name not like 'sqlite_%'",
    )
    .all()
    .map((row) => String(row["name"]));

  for (const table of tables) {
    const columns = sqlite
      .prepare(`pragma table_info("${table}")`)
      .all()
      .map((row) => String(row["name"]));

    const json = (prefix: string) =>
      `json_object(${columns.map((column) => `'${column}', ${prefix}."${column}"`).join(", ")})`;

    const local = "(select downloading from ps_state) = 0";

    sqlite.exec(`
      create trigger "${table}_put" after insert on "${table}" when ${local}
      begin
        insert into ps_crud (op, tbl, row_id, data) values ('PUT', '${table}', new.id, ${json("new")});
      end;
      create trigger "${table}_patch" after update on "${table}" when ${local}
      begin
        insert into ps_crud (op, tbl, row_id, data, old) values ('PATCH', '${table}', new.id, ${json("new")}, ${json("old")});
      end;
      create trigger "${table}_delete" after delete on "${table}" when ${local}
      begin
        insert into ps_crud (op, tbl, row_id, old) values ('DELETE', '${table}', old.id, ${json("old")});
      end;
    `);
  }

  const entryOf = (row: Row): CrudEntryLike & { readonly seq: number } => {
    const data =
      typeof row["data"] === "string"
        ? (JSON.parse(row["data"]) as Row)
        : undefined;

    const old =
      typeof row["old"] === "string"
        ? (JSON.parse(row["old"]) as Row)
        : undefined;

    const op = String(row["op"]);

    // A PUT carries the row without its id; a PATCH carries the changed
    // columns and the row before the change.
    const opData =
      data === undefined
        ? undefined
        : Object.fromEntries(
            Object.entries(data).filter(
              ([column, value]) =>
                column !== "id" && (op === "PUT" || old?.[column] !== value),
            ),
          );

    return {
      seq: Number(row["seq"]),
      op,
      table: String(row["tbl"]),
      id: String(row["row_id"]),
      ...(opData === undefined ? {} : { opData }),
      ...(old === undefined ? {} : { previousValues: old }),
    };
  };

  return {
    sqlite,
    queue: {
      getCrudBatch: (limit = 100) => {
        const rows = sqlite
          .prepare("select * from ps_crud order by seq limit ?")
          .all(limit);

        if (rows.length === 0) {
          return Promise.resolve(null);
        }

        const crud = rows.map(entryOf);
        const last = crud.at(-1)!.seq;

        return Promise.resolve({
          crud,
          complete: () => {
            sqlite.prepare("delete from ps_crud where seq <= ?").run(last);

            return Promise.resolve();
          },
        });
      },
    },
    download: (table, rows) => {
      sqlite.exec("update ps_state set downloading = 1");

      try {
        for (const row of rows) {
          const columns = Object.keys(row);

          sqlite
            .prepare(
              `insert or replace into "${table}" (${columns.map((column) => `"${column}"`).join(", ")}) values (${columns.map(() => "?").join(", ")})`,
            )
            .run(...(Object.values(row) as SQLInputValue[]));
        }
      } finally {
        sqlite.exec("update ps_state set downloading = 0");
      }
    },
    run: (sql, ...parameters) => {
      sqlite.prepare(sql).run(...parameters);
    },
    all: (sql, ...parameters) => sqlite.prepare(sql).all(...parameters),
    pending: () =>
      Number(sqlite.prepare("select count(*) as n from ps_crud").get()!["n"]),
  };
}
