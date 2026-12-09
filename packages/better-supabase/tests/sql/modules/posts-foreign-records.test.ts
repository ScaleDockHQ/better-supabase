import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  READER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";
const BLOCKS = ["messaging", "comments", "reactions", "moderation", "posts"];
const SOMEONE = "00000000-0000-4000-8000-0000000000d1";

// The rows go straight into the tables: the checks under test don't depend on
// how a post was written.
const setup = (author: string): string =>
  [
    `  insert into auth.users (id) values ${[...new Set([author, SOMEONE])].map((id) => `('${id}')`).join(", ")};`,
    seed(
      "board",
      `insert into ${T}.post_boards (tenant_id, key, name) values ('${OTHER}', 'ideas', 'Ideas')`,
    ),
    seed(
      "post",
      `insert into ${T}.posts (tenant_id, board_id, author_id, title) values ('${OTHER}', $board, '${author}', 'A post')`,
    ),
    seed(
      "other",
      `insert into ${T}.posts (tenant_id, board_id, author_id, title) values ('${OTHER}', $board, '${SOMEONE}', 'Another post')`,
    ),
  ].join("\n");

const POST_CALLS = [
  "update_post($id, '{}'::jsonb)",
  "set_post_state($id, '{}'::jsonb)",
  "merge_posts($id, $other)",
  "archive_post($id)",
  "restore_post($id)",
  "purge_post($id)",
];

describe("posts of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: BLOCKS,
    setup: setup(SOMEONE),
    read: "posts.read",
    calls: {
      board: [`create_post($id, '{"title": "Hello"}'::jsonb)`],
      post: POST_CALLS,
    },
    forbidden: "42501 POST_FORBIDDEN %",
    holder: true,
  });
});

// A reader sees their own post as the select policy says, and may change,
// archive, restore and purge it, but only a moderator sets its state or merges
// it.
describe("posts of another organization, for their author", BOOT, () => {
  foreignRecordTests({
    blocks: BLOCKS,
    setup: setup(READER),
    read: "posts.read",
    calls: { post: POST_CALLS },
    admits: new Set([
      "update_post",
      "archive_post",
      "restore_post",
      "purge_post",
    ]),
    forbidden: "42501 POST_FORBIDDEN %",
  });
});
