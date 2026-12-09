import { describe, expect, it } from "vitest";

import type { Result } from "../../src/core/result.ts";
import type {
  CrudEntryLike,
  PackLocalTable,
  PackResolution,
  PackTableRoute,
} from "../../src/powersync/index.ts";

import { dbError } from "../../src/core/errors.ts";
import { err, ok } from "../../src/core/result.ts";
import {
  createUploadConnector,
  packRoutes,
} from "../../src/powersync/index.ts";
import { createDevice } from "../fixtures/powersync-device.ts";
import { technicianDay } from "../fixtures/technician-day.ts";

const ORG = "00000000-0000-4000-8000-000000000001";
const TECH = "00000000-0000-4000-8000-0000000000a1";
const JOB = "00000000-0000-4000-8000-0000000000b1";
const TASK = "00000000-0000-4000-8000-0000000000c1";
const STEP = "00000000-0000-4000-8000-0000000000c2";
const SHEET = "00000000-0000-4000-8000-0000000000d1";
const REQUEST = "00000000-0000-4000-8000-0000000000e1";
const SIGNATURE = "00000000-0000-4000-8000-0000000000e2";

type Row = Record<string, unknown>;

/** The server's clock while the device uploads. */
const NOW = "2026-12-09T10:10:00Z";

/** The tables of the pack on the device, as `powersync streams` names them. */
const local = {
  jobs: {
    table: "work_orders",
    columns: { id: "id", status: "status", updatedAt: "updated_at" },
  },
  parts: { table: "work_order_parts", columns: { id: "id" } },
  tasks: { table: "tasks", columns: { id: "id" } },
  checklist: {
    table: "task_checklist_items",
    columns: { id: "id", done: "done", doneAt: "done_at" },
  },
  customers: { table: "companies", columns: { id: "id" } },
  assets: { table: "assets", columns: { id: "id" } },
  worksheets: {
    table: "form_submissions",
    columns: { id: "id", status: "status", updatedAt: "updated_at" },
  },
  templates: { table: "form_versions", columns: { id: "id" } },
  signature_requests: { table: "signature_requests", columns: { id: "id" } },
  signatures: { table: "signatures", columns: { id: "id" } },
  catalog: { table: "product_variants", columns: { id: "id" } },
} satisfies Record<string, PackLocalTable>;

const DDL = [
  `create table work_orders (id text primary key, tenant_id text, title text, priority text, status text, technician_id text, starts_at text, arrived_at text, completed_at text, completion_note text, updated_at text)`,
  `create table tasks (id text primary key, tenant_id text, title text)`,
  `create table task_checklist_items (id text primary key, tenant_id text, task_id text, title text, done integer, done_at text)`,
  `create table form_submissions (id text primary key, tenant_id text, subject_type text, subject_id text, respondent_id text, answers text, status text, updated_at text)`,
  `create table signature_requests (id text primary key, tenant_id text, subject_type text, subject_id text, status text)`,
  `create table signatures (id text primary key, tenant_id text, request_id text, signer text, method text, typed_name text, signed_at text)`,
];

/**
 * The server: block tables that take writes only through their functions, as
 * `update_work_order`, `set_task_checklist_item`, `save_form_submission` and
 * `sign` do. A signature is never changed, and a submitted worksheet is final.
 */
function createServer(rows: Record<string, Row[]>) {
  const tables = new Map(
    Object.entries(rows).map(([table, list]) => [
      table,
      new Map(list.map((row) => [String(row["id"]), { ...row }])),
    ]),
  );

  const calls: string[] = [];

  const read =
    (table: string): NonNullable<PackTableRoute["read"]> =>
    (id) =>
      Promise.resolve(ok(tables.get(table)?.get(id) ?? null));

  const write =
    (table: string, fn: string) =>
    (entry: CrudEntryLike): Promise<Result<unknown>> => {
      calls.push(`${fn} ${entry.op} ${entry.id}`);
      const store = tables.get(table)!;
      const current = store.get(entry.id);

      switch (entry.op) {
        case "PUT": {
          if (current !== undefined) {
            return Promise.resolve(
              err(dbError("conflict", `${entry.id} exists`)),
            );
          }

          store.set(entry.id, { ...entry.opData, id: entry.id });

          return Promise.resolve(ok({ id: entry.id }));
        }

        case "PATCH": {
          if (current === undefined) {
            return Promise.resolve(err(dbError("not_found", entry.id)));
          }

          if (table === "form_submissions" && current["status"] !== "draft") {
            return Promise.resolve(
              err(dbError("invalid_request", "the worksheet is final")),
            );
          }

          // The block's trigger stamps the write.
          store.set(entry.id, {
            ...current,
            ...entry.opData,
            ...("updated_at" in current ? { updated_at: NOW } : {}),
          });

          return Promise.resolve(ok({ id: entry.id }));
        }

        default: {
          return Promise.resolve(
            err(dbError("forbidden", `${fn} can't ${entry.op}`)),
          );
        }
      }
    };

  const row = (table: string, id: string): Row | undefined =>
    tables.get(table)?.get(id);

  /** An edit in the office, straight on the server. */
  const edit = (table: string, id: string, patch: Row): void => {
    tables.get(table)!.set(id, { ...row(table, id)!, ...patch });
  };

  return { read, write, row, edit, calls, tables };
}

function setup() {
  const server = createServer({
    work_orders: [
      {
        id: JOB,
        tenant_id: ORG,
        title: "Boiler service",
        priority: "normal",
        status: "scheduled",
        technician_id: TECH,
        starts_at: "2026-12-09T09:00:00Z",
        arrived_at: null,
        completed_at: null,
        completion_note: null,
        updated_at: "2026-12-09T07:00:00Z",
      },
    ],
    tasks: [{ id: TASK, tenant_id: ORG, title: "Annual boiler check" }],
    task_checklist_items: [
      {
        id: STEP,
        tenant_id: ORG,
        task_id: TASK,
        title: "Check flue gas",
        done: 0,
        done_at: null,
      },
    ],
    form_submissions: [
      {
        id: SHEET,
        tenant_id: ORG,
        subject_type: "work_order",
        subject_id: JOB,
        respondent_id: TECH,
        answers: "{}",
        status: "draft",
        updated_at: "2026-12-09T07:00:00Z",
      },
    ],
    signature_requests: [
      {
        id: REQUEST,
        tenant_id: ORG,
        subject_type: "work_order",
        subject_id: JOB,
        status: "pending",
      },
    ],
    signatures: [],
  });

  const device = createDevice(DDL);

  // The morning sync, while the technician still has a connection.
  for (const table of server.tables.keys()) {
    device.download(table, [...server.tables.get(table)!.values()]);
  }

  const resolutions: PackResolution[] = [];

  const connector = createUploadConnector({
    endpoint: "https://powersync.test",
    supabase: {
      auth: {
        getSession: () =>
          Promise.resolve({ data: { session: { access_token: "token" } } }),
      },
    },
    tables: packRoutes(
      technicianDay,
      local,
      {
        jobs: {
          write: server.write("work_orders", "update_work_order"),
          read: server.read("work_orders"),
        },
        parts: { write: server.write("work_order_parts", "record_part") },
        checklist: {
          write: server.write("task_checklist_items", "set_checklist_item"),
          read: server.read("task_checklist_items"),
        },
        worksheets: {
          write: server.write("form_submissions", "save_form_submission"),
          read: server.read("form_submissions"),
        },
        signatures: { write: server.write("signatures", "sign") },
      },
      { onResolved: (resolution) => resolutions.push(resolution) },
    ),
  });

  return { server, device, connector, resolutions };
}

describe("a technician's day offline with the technician_day pack", () => {
  it("opens, edits and signs a job offline, then syncs on reconnect under the declared rules", async () => {
    const { server, device, connector, resolutions } = setup();

    // Offline: the technician opens today's job from the device.
    const [job] = device.all(
      "select * from work_orders where technician_id = ? and starts_at >= ? and starts_at < ?",
      TECH,
      "2026-12-09T00:00:00Z",
      "2026-12-10T00:00:00Z",
    );

    expect(job).toMatchObject({ id: JOB, status: "scheduled" });

    // They arrive, tick the step, fill in the worksheet and close the job.
    device.run(
      "update work_orders set status = 'on_site', arrived_at = ?, updated_at = ? where id = ?",
      "2026-12-09T09:05:00Z",
      "2026-12-09T09:05:00Z",
      JOB,
    );
    device.run(
      "update task_checklist_items set done = 1, done_at = ? where id = ?",
      "2026-12-09T09:30:00Z",
      STEP,
    );
    device.run(
      "update form_submissions set answers = ?, status = 'submitted', updated_at = ? where id = ?",
      '{"pressure":1.4}',
      "2026-12-09T09:40:00Z",
      SHEET,
    );
    device.run(
      "update work_orders set status = 'done', completed_at = ?, completion_note = ?, updated_at = ? where id = ?",
      "2026-12-09T09:45:00Z",
      "Replaced the valve",
      "2026-12-09T09:45:00Z",
      JOB,
    );

    // The customer signs on the technician's device.
    device.run(
      "insert into signatures (id, tenant_id, request_id, signer, method, typed_name, signed_at) values (?, ?, ?, ?, 'drawn', 'A. Customer', ?)",
      SIGNATURE,
      ORG,
      REQUEST,
      TECH,
      "2026-12-09T09:50:00Z",
    );

    expect(device.pending()).toBe(5);

    // Meanwhile the office raises the priority and renames the job, after the
    // technician's last edit, and unticks the step before the technician
    // ticked it.
    server.edit("work_orders", JOB, {
      priority: "urgent",
      title: "Boiler service (warranty)",
      updated_at: "2026-12-09T10:00:00Z",
    });
    server.edit("task_checklist_items", STEP, {
      done: 0,
      done_at: "2026-12-09T09:00:00Z",
    });

    // Reconnect: PowerSync calls uploadData until the queue is empty.
    await connector.uploadData(device.queue);

    expect(device.pending()).toBe(0);
    expect(connector.rejected.current()).toStrictEqual([]);

    // The job merges: the office keeps its title and priority, the technician
    // keeps the progress and the note, and the status only moves forward.
    expect(server.row("work_orders", JOB)).toMatchObject({
      title: "Boiler service (warranty)",
      priority: "urgent",
      status: "done",
      arrived_at: "2026-12-09T09:05:00Z",
      completed_at: "2026-12-09T09:45:00Z",
      completion_note: "Replaced the valve",
    });

    // The later tick wins the step.
    expect(server.row("task_checklist_items", STEP)).toMatchObject({
      done: 1,
      done_at: "2026-12-09T09:30:00Z",
    });

    // The worksheet was a draft on the server, so the submission lands.
    expect(server.row("form_submissions", SHEET)).toMatchObject({
      status: "submitted",
      answers: '{"pressure":1.4}',
    });

    // The signature is inserted once.
    expect(server.row("signatures", SIGNATURE)).toMatchObject({
      request_id: REQUEST,
      typed_name: "A. Customer",
    });

    expect(
      resolutions.map(({ table, rule, winner }) => [table, rule, winner]),
    ).toStrictEqual([
      ["jobs", "merge", "merged"],
      ["jobs", "merge", "merged"],
    ]);

    expect(server.calls).toStrictEqual([
      `update_work_order PATCH ${JOB}`,
      `set_checklist_item PATCH ${STEP}`,
      `save_form_submission PATCH ${SHEET}`,
      `update_work_order PATCH ${JOB}`,
      `sign PUT ${SIGNATURE}`,
    ]);
  });

  it("keeps the server's row where the rule says so and never changes a final form or a signature", async () => {
    const { server, device, connector } = setup();

    // The office finished the step after the technician did, and a reviewer
    // already accepted the worksheet.
    device.run(
      "update task_checklist_items set done = 1, done_at = ? where id = ?",
      "2026-12-09T09:30:00Z",
      STEP,
    );
    device.run(
      "update form_submissions set answers = ?, updated_at = ? where id = ?",
      '{"pressure":2}',
      "2026-12-09T09:40:00Z",
      SHEET,
    );
    device.run(
      "insert into signatures (id, tenant_id, request_id, signer, method, typed_name, signed_at) values (?, ?, ?, ?, 'typed', 'A. Customer', ?)",
      SIGNATURE,
      ORG,
      REQUEST,
      TECH,
      "2026-12-09T09:50:00Z",
    );
    device.run(
      "update signatures set typed_name = 'Someone else' where id = ?",
      SIGNATURE,
    );
    // A job can't move back: the merge drops a status the server is past.
    device.run(
      "update work_orders set status = 'en_route', updated_at = ? where id = ?",
      "2026-12-09T08:30:00Z",
      JOB,
    );

    server.edit("task_checklist_items", STEP, {
      done: 0,
      done_at: "2026-12-09T10:00:00Z",
    });
    server.edit("form_submissions", SHEET, {
      status: "reviewed",
      updated_at: "2026-12-09T09:35:00Z",
    });
    server.edit("work_orders", JOB, {
      status: "on_site",
      updated_at: "2026-12-09T09:00:00Z",
    });
    // An earlier upload of the signature landed before the connection dropped.
    server.tables
      .get("signatures")!
      .set(SIGNATURE, { id: SIGNATURE, typed_name: "A. Customer" });

    await connector.uploadData(device.queue);

    expect(device.pending()).toBe(0);
    expect(server.row("task_checklist_items", STEP)).toMatchObject({ done: 0 });
    expect(server.row("form_submissions", SHEET)).toMatchObject({
      status: "reviewed",
      answers: "{}",
    });
    expect(server.row("signatures", SIGNATURE)).toMatchObject({
      typed_name: "A. Customer",
    });
    expect(server.row("work_orders", JOB)).toMatchObject({ status: "on_site" });

    expect(
      connector.rejected
        .current()
        .map(({ entry, outcome, error }) => [entry.table, outcome, error.kind]),
    ).toStrictEqual([
      ["form_submissions", "conflict", "conflict"],
      ["signatures", "discard", "invalid_request"],
    ]);
  });

  it("refuses a change to a table the pack holds read-only", async () => {
    const { device, connector } = setup();

    device.run("update tasks set title = 'Renamed' where id = ?", TASK);
    await connector.uploadData(device.queue);

    expect(
      connector.rejected
        .current()
        .map(({ entry, outcome, error }) => [entry.table, outcome, error.kind]),
    ).toStrictEqual([["tasks", "discard", "forbidden"]]);
  });
});
