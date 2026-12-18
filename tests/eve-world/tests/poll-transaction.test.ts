import { defineScenarios } from "../src/scenarios.ts";

defineScenarios("eve start (built), poll delivery, transaction connection", {
  command: "start",
  delivery: "poll",
  connection: "transaction",
});
