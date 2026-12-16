import type { BlockMachine } from "../machines.ts";

import {
  SHIPMENT_STATUSES,
  TRACKING_STATUSES,
} from "../../blocks/shipments/statuses.ts";

/** A shipment shows its latest tracking event, in whatever order they come. */
const tracked = (status: string): readonly string[] =>
  TRACKING_STATUSES.filter((each) => each !== status);

export const SHIPMENT_MACHINES: readonly BlockMachine[] = [
  {
    entity: "shipment",
    subject: "shipments",
    table: "shipments",
    states: SHIPMENT_STATUSES,
    initial: ["draft", "label_created"],
    final: ["cancelled"],
    transitions: {
      label: {
        from: ["draft", ...tracked("label_created")],
        to: "label_created",
        permission: "manage",
      },
      move: { from: ["draft", ...tracked("in_transit")], to: "in_transit" },
      take_out: {
        from: ["draft", ...tracked("out_for_delivery")],
        to: "out_for_delivery",
      },
      deliver: { from: ["draft", ...tracked("delivered")], to: "delivered" },
      hold_up: { from: ["draft", ...tracked("exception")], to: "exception" },
      return: { from: ["draft", ...tracked("returned")], to: "returned" },
      cancel: {
        from: ["draft", "label_created"],
        to: "cancelled",
        permission: "manage",
      },
    },
    event: "block",
  },
];
