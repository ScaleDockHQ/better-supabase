import { defineScenarios } from "../src/scenarios.ts";

// Postgres calls the server back through `host.docker.internal`, so this runs on a machine
// with the local stack in Docker (CI included) and nowhere else.
defineScenarios("eve start (built), pg_net delivery, session connection", {
  command: "start",
  delivery: "pg_net",
});
