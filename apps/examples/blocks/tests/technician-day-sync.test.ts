import { dbError, err, ok } from "better-supabase";
import { Temporal } from "temporal-polyfill";
import { describe, expect, it } from "vitest";

import {
  jobRoute,
  technicianDayConnector,
} from "../src/technician-day-sync.ts";
import { technicianDay } from "../src/technician-day.ts";

const write = () => Promise.resolve(ok(undefined));

describe("technician day sync", () => {
  it("builds a connector over every table of the pack", async () => {
    const local = Object.fromEntries(
      Object.keys(technicianDay.tables).map((key) => [
        key,
        {
          table: key,
          columns: {
            updatedAt: "updated_at",
            doneAt: "done_at",
            status: "status",
          },
        },
      ]),
    );

    const connector = technicianDayConnector({
      endpoint: "https://powersync.example.com",
      supabase: {
        auth: {
          getSession: () =>
            Promise.resolve({ data: { session: null }, error: null }),
        },
      },
      local,
      dispatch: {
        get: () => Promise.reject(new Error("unused")),
        setStatus: () => Promise.reject(new Error("unused")),
      } as never,
      routes: {
        parts: { write },
        checklist: { write },
        worksheets: { write },
        signatures: { write },
      },
    });

    expect(await connector.fetchCredentials()).toBeNull();
  });

  it("moves a job on through setStatus and reads the server's row through get", async () => {
    const calls: unknown[] = [];
    const updatedAt = Temporal.Instant.from("2026-12-09T10:00:00Z");

    // SAFETY: the route awaits the results; a promise stands in for AsyncResult.
    const route = jobRoute({
      get: (id: string) =>
        Promise.resolve(
          id === "gone"
            ? err(dbError("not_found", "gone"))
            : ok({ status: "on_site", completionNote: "x", updatedAt }),
        ),
      setStatus: (input: { readonly id: string; readonly note?: string }) => {
        calls.push(input);

        return Promise.resolve(ok({}));
      },
    } as never);

    expect(await route.read!("j")).toStrictEqual(
      ok({
        status: "on_site",
        completion_note: "x",
        updated_at: "2026-12-09T10:00:00Z",
      }),
    );
    expect(await route.read!("gone")).toStrictEqual(ok(null));

    await route.write({
      op: "PATCH",
      table: "work_orders",
      id: "j",
      opData: { status: "done", completion_note: "Replaced the valve" },
    });

    expect(calls).toStrictEqual([
      { id: "j", status: "done", note: "Replaced the valve" },
    ]);
    expect(
      await route.write({
        op: "PATCH",
        table: "work_orders",
        id: "j",
        opData: { title: "x" },
      }),
    ).toMatchObject({ ok: false, error: { kind: "unsupported" } });
  });
});
