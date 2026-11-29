import { defineSchedule } from "eve/schedules";

// The channel route is what holds `emit`. This schedule is the minute safety
// net: it calls that route on the app. The outbox kick can call the same
// route directly. Without APP_URL there is no server to call.
export default defineSchedule({
  cron: "* * * * *",
  run: async () => {
    const base = process.env["APP_URL"];

    if (base === undefined || base === "") {
      return;
    }

    await fetch(new URL("/subscriptions", base), { method: "POST" });
  },
});
