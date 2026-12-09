import { Pool } from "pg";
import { afterAll, describe, expect, it } from "vitest";

import type { TestUser } from "./block-session.ts";

import { withBlockSubjects } from "../../src/config/block-subjects.ts";
import { BlockSession, dbUrl, reachable } from "./block-session.ts";

const live = await reachable();

describe.skipIf(!live)(
  "a block's record type under provider action keys",
  () => {
    const pool = new Pool({ connectionString: dbUrl, max: 2 });

    afterAll(() => pool.end());

    it("checks the key the provider maps the block's read action to", async () => {
      const s = await BlockSession.open(pool);

      try {
        // The calendar block's event type, resolved as the config resolves it
        // with a provider that maps the block's read and write actions.
        const derived = withBlockSubjects({}, ["calendar"], {}, undefined, {
          calendar: { read: "cal.view", write: "cal.edit" },
        });

        const event = derived["calendar_event"];

        expect(event?.permissions).toMatchObject({
          read: "cal.view",
          write: "cal.edit",
        });

        await s.rows(
          `create table public.bsb_key_events (
           id uuid primary key default gen_random_uuid(),
           tenant_id uuid not null,
           title text not null,
           description text,
           location text
         )`,
        );
        await s.rows("grant select on public.bsb_key_events to authenticated");
        await s.install(["permissions", "organizations", "subjects"], {
          modules: {
            permissions: {
              roles: {
                owner: ["*"],
                provider_reader: ["cal.view"],
                default_reader: ["calendar.read"],
              },
            },
          },
          subjects: {
            calendar_event: { ...event!, table: "public.bsb_key_events" },
          },
        });

        const owner = await s.user("owner");
        const holder = await s.user("holder");
        const legacy = await s.user("legacy");

        const organization = await s.organization(owner, {
          provider_reader: holder,
          default_reader: legacy,
        });

        await s.service();

        const [row] = await s.rows<{ id: string }>(
          "insert into public.bsb_key_events (tenant_id, title) values ($1, 'Standup') returning id",
          [organization],
        );

        const canRead = async (user: TestUser) => {
          await s.asRole(user);

          const allowed = await s.value<boolean>(
            "better_supabase.can_subject('calendar_event', $1, 'read')",
            [row!.id],
          );

          await s.service();

          return allowed;
        };

        expect(await canRead(holder)).toBe(true);
        expect(await canRead(legacy)).toBe(false);
      } finally {
        await s.close();
      }
    });
  },
);
