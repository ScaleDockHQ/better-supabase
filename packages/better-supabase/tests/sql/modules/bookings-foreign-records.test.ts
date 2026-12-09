import { describe } from "vitest";

import type { BlockSqlContext } from "../../../src/sql/context.ts";

import { RECURRENCE } from "../../../src/sql/modules/recurrence.ts";
import {
  BOOT,
  foreignRecordTests,
  OTHER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";

// The recurrence file sorts after bookings, whose functions read it when they
// are created.
const PRELUDE = `create schema if not exists better_supabase;
${RECURRENCE.build(
  // SAFETY: the recurrence build reads nothing from the context.
  {} as unknown as BlockSqlContext,
  {},
)}`;

describe("bookings of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["recurrence", "bookings"],
    prelude: PRELUDE,
    // The rows go straight into the tables: the checks under test don't depend
    // on how a resource, exception or service was created.
    setup: [
      seed(
        "resource",
        `insert into ${T}.booking_resources (tenant_id, name) values ('${OTHER}', 'Room 1')`,
      ),
      seed(
        "exception",
        `insert into ${T}.booking_exceptions (tenant_id, resource_id, during) values ('${OTHER}', (select id from public.foreign_ids where kind = 'resource'), tstzrange(now(), now() + interval '1 hour'))`,
      ),
      seed(
        "service",
        `insert into ${T}.booking_services (tenant_id, name, duration) values ('${OTHER}', 'Fitting', interval '30 minutes')`,
      ),
    ].join("\n"),
    read: "bookings.read",
    calls: {
      resource: [
        `set_booking_availability($id, '{"hours": []}'::jsonb)`,
        "create_booking_exception($id, now(), now() + interval '1 hour', false, 'Holiday')",
      ],
      exception: ["delete_booking_exception($id)"],
      service: [
        "available_slots($id, now(), now() + interval '1 day')",
        `hold_booking($id, $resource, now() + interval '1 day', '{"name": "Ann", "email": "ann@example.com"}'::jsonb)`,
      ],
    },
    returns: new Set(["delete_booking_exception"]),
    // A reader sees the open slots of a service; holding one needs
    // bookings.create.
    admits: new Set(["available_slots"]),
    forbidden: "42501 BOOKING_FORBIDDEN %",
    holder: true,
  });
});
