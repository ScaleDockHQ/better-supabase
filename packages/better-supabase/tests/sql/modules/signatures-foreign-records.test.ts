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

// The fixture's holder of every permission, here also a signer, so the holder
// check reaches decline and sign.
const HOLDER = "00000000-0000-4000-8000-0000000000c1";

const CALLS = {
  request: [
    "decline_signature_request($id, 'no')",
    "cancel_signature_request($id)",
    "get_signature_request($id)",
    "sign_signature($id, 'click')",
  ],
};

const setup = (signer: string, requester: string): string =>
  [
    seed(
      "version",
      `insert into ${T}.versions (tenant_id, subject_type, subject_id, number, content_hash, content) values ('${OTHER}', 'note', 'n-1', 1, 'h1', '{}'::jsonb)`,
    ),
    seed(
      "request",
      `insert into ${T}.signature_requests (tenant_id, subject_type, subject_id, version_id, content_hash, signers, requested_by) values ('${OTHER}', 'note', 'n-1', $version, 'h1', array['${signer}']::uuid[], '${requester}')`,
    ),
  ].join("\n");

describe("signature requests of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["signatures"],
    setup: setup(HOLDER, SOMEONE),
    read: "signatures.read",
    calls: CALLS,
    reads: new Set(["get_signature_request"]),
    forbidden: "42501 SIGNATURE_FORBIDDEN %",
    holder: true,
  });
});

describe(
  "signature requests of another organization, for their signer and requester",
  BOOT,
  () => {
    // A signer sees the request without signatures.read, as the select policy
    // decides, and its requester keeps the request they sent: they may decline,
    // cancel, read and sign it.
    foreignRecordTests({
      blocks: ["signatures"],
      setup: setup(READER, READER),
      read: "signatures.request",
      calls: CALLS,
      admits: new Set([
        "decline_signature_request",
        "cancel_signature_request",
        "get_signature_request",
        "sign_signature",
      ]),
      forbidden: "42501 SIGNATURE_FORBIDDEN %",
    });
  },
);
