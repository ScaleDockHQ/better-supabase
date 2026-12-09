import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  READER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";
const SOMEONE = "00000000-0000-4000-8000-0000000000e1";

// PGlite has no pgmq, which the queue block behind reminders uses. Its schema
// calls pgmq only at run time and its data file lists the queues, so an empty
// list_queues lets it install.
const PRELUDE = `create schema if not exists pgmq;
create function pgmq.list_queues() returns table (queue_name text) language sql as $$ select null::text where false $$;`;

const CALLS = {
  contract: [
    "update_contract($id, '{}'::jsonb)",
    "transition_contract($id, 'submit')",
    `send_contract_for_signature($id, array['${SOMEONE}']::uuid[])`,
    "upsert_contract_obligation($id, 'Pay the deposit')",
  ],
  obligation: [
    "set_contract_obligation_status($id, 'done')",
    "delete_contract_obligation($id)",
  ],
};

const setup = (owner: string): string =>
  [
    seed(
      "contract",
      `insert into ${T}.contracts (tenant_id, title, owner_id) values ('${OTHER}', 'Lease', '${owner}')`,
    ),
    seed(
      "obligation",
      `insert into ${T}.contract_obligations (tenant_id, contract_id, title, owner_id) values ('${OTHER}', $contract, 'Pay rent', '${owner}')`,
    ),
  ].join("\n");

describe("contracts of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["contracts"],
    prelude: PRELUDE,
    setup: setup(SOMEONE),
    read: "contracts.read",
    calls: CALLS,
    forbidden: "42501 CONTRACT_FORBIDDEN %",
    holder: true,
  });
});

describe("contracts of another organization, for their owner", BOOT, () => {
  // The owner sees their contract and obligation without contracts.read, as
  // the select policies decide: they may mark their obligation, and the other
  // calls refuse them.
  foreignRecordTests({
    blocks: ["contracts"],
    prelude: PRELUDE,
    setup: setup(READER),
    read: "organization.read",
    calls: CALLS,
    admits: new Set(["set_contract_obligation_status"]),
    forbidden: "42501 CONTRACT_FORBIDDEN %",
  });
});
