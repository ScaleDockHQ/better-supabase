import { createOutbox } from "better-supabase/blocks/outbox";
import { supabaseSubscriptions } from "better-supabase/eve";
import { defineChannel } from "eve/channels";

import { transport } from "../lib/blocks";

// App tables that set `events` write `<table>.created`, `.updated` and
// `.deleted` into the outbox. The relay emits each one to the sessions
// subscribed to that tenant, and to one subject when the event has one.
export const dealSubscriptions = supabaseSubscriptions({
  outbox: createOutbox({ transport, source: "https://app.example" }),
  events: [{ type: "deal.updated", description: "A deal changed" }],
});

export default defineChannel({
  experimental: { subscriptions: dealSubscriptions.definition },
  routes: [dealSubscriptions.relayRoute],
});
