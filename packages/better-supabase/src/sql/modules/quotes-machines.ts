import type { BlockMachine } from "../machines.ts";

export const QUOTE_MACHINES: readonly BlockMachine[] = [
  {
    entity: "quote",
    subject: "quotes",
    table: "quotes",
    states: [
      "draft",
      "sent",
      "viewed",
      "accepted",
      "rejected",
      "changes_requested",
      "expired",
      "withdrawn",
    ],
    initial: ["draft"],
    final: ["accepted"],
    transitions: {
      // With `resend` a closed quote goes out again as a new revision. With
      // `workingCopy` one the customer opened gets its next version.
      send: {
        from: [
          "draft",
          "viewed",
          "changes_requested",
          "rejected",
          "withdrawn",
          "expired",
        ],
        to: "sent",
        flagged: { viewed: "workingCopy" },
        permission: "write",
      },
      view: { from: ["sent"], to: "viewed" },
      accept: { from: ["sent", "viewed"], to: "accepted", humanOnly: true },
      reject: { from: ["sent", "viewed"], to: "rejected", humanOnly: true },
      request_changes: {
        from: ["sent", "viewed"],
        to: "changes_requested",
        humanOnly: true,
      },
      expire: { from: ["sent", "viewed"], to: "expired" },
      revise: {
        from: [
          "sent",
          "viewed",
          "rejected",
          "changes_requested",
          "expired",
          "withdrawn",
        ],
        to: "draft",
        permission: "write",
      },
      withdraw: {
        from: ["draft", "sent", "viewed", "changes_requested", "expired"],
        to: "withdrawn",
        permission: "write",
      },
    },
  },
];
