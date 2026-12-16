import type { BlockMachine } from "../machines.ts";

export const CONTRACT_MACHINES: readonly BlockMachine[] = [
  {
    entity: "contract",
    subject: "contracts",
    table: "contracts",
    states: [
      "draft",
      "in_review",
      "out_for_signature",
      "active",
      "expired",
      "terminated",
    ],
    initial: ["draft"],
    final: ["expired", "terminated"],
    transitions: {
      submit: { from: ["draft"], to: "in_review", permission: "write" },
      return: { from: ["in_review"], to: "draft", permission: "write" },
      send_for_signature: {
        from: ["in_review"],
        to: "out_for_signature",
        permission: "manage",
      },
      recall: {
        from: ["out_for_signature"],
        to: "in_review",
        permission: "manage",
      },
      activate: {
        from: ["in_review"],
        to: "active",
        permission: "manage",
        humanOnly: true,
      },
      sign: { from: ["out_for_signature"], to: "active", humanOnly: true },
      expire: { from: ["active"], to: "expired" },
      terminate: {
        from: ["draft", "in_review", "out_for_signature", "active"],
        to: "terminated",
        permission: "manage",
      },
    },
    event: "block",
  },
  {
    entity: "contract_obligation",
    subject: "obligations",
    table: "obligations",
    states: ["open", "done", "waived"],
    initial: ["open"],
    final: [],
    transitions: {
      complete: { from: ["open", "waived"], to: "done", permission: "write" },
      waive: { from: ["open", "done"], to: "waived", permission: "write" },
      reopen: { from: ["done", "waived"], to: "open", permission: "write" },
    },
    event: "block",
  },
];
