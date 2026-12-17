import type { BookingSlot } from "../../blocks/bookings/bookings.ts";
import type { UiView } from "../ui.ts";
import type { BlockViewOptions } from "./document.ts";

import { blockView, viewDocument } from "./document.ts";

/** The texts of `bookingPickerView`. */
export interface BookingPickerLabels {
  readonly heading: string;
  readonly empty: string;
  readonly book: string;
  readonly booking: string;
  readonly booked: string;
  readonly failed: string;
  readonly chosen: string;
  readonly incomplete: string;
  readonly cancelled: string;
}

const LABELS: BookingPickerLabels = {
  heading: "Pick a time",
  empty: "There are no free times in this period.",
  book: "Book this time",
  booking: "Booking",
  booked: "Booked.",
  failed: "The booking did not go through.",
  chosen: "Ask the assistant to book this time.",
  incomplete: "More times are free than are shown here.",
  cancelled: "The times were not loaded.",
};

/** What the tool behind `bookingPickerView` returns. */
export interface BookingPickerData {
  readonly serviceId: string;
  /** The slots of `bsb.bookings.availableSlots()`. */
  readonly slots: readonly BookingSlot[];
}

export interface BookingPickerOptions extends BlockViewOptions<BookingPickerLabels> {
  /**
   * The tool the button calls with `serviceId`, `resourceId` and `startsAt`. It
   * runs as the signed-in user with the tool's own permission and approval,
   * like a call from the model.
   */
  readonly holdTool: string;
}

const CSS = `
.slots { display: flex; flex-wrap: wrap; gap: 0.5rem; margin: 0; padding: 0; list-style: none; }
.actions { margin-top: 1rem; }
`;

const SCRIPT = `
const { labels, holdTool } = config;

/** A slot's wall-clock time, which has no zone, read as UTC to format it. */
const at = (slot) => new Date(String(slot.localStart) + "Z");

const format = (date, options) =>
  Number.isNaN(date.getTime()) ? "" : new Intl.DateTimeFormat(host.locale, { timeZone: "UTC", ...options }).format(date);

const label = (slot) => format(at(slot), { dateStyle: "full", timeStyle: "short" });

const show = (result) => {
  const data = result.structuredContent;

  if (result.isError || !Array.isArray(data?.slots)) {
    root.replaceChildren(el("p", { class: "notice" }, textOf(result)));
    return;
  }

  if (data.slots.length === 0) {
    root.replaceChildren(el("h1", {}, labels.heading), el("p", {}, labels.empty));
    return;
  }

  const canCall = host.capabilities.serverTools !== undefined;
  const days = Map.groupBy(data.slots, (slot) => String(slot.localStart).slice(0, 10));
  const status = el("p", { role: "status" });
  const buttons = new Map();
  let chosen;

  const book = el("button", { type: "button", class: "primary", disabled: true, onclick: async () => {
    const slot = chosen;
    if (slot === undefined) return;
    setBusy(true);
    status.textContent = labels.booking;

    try {
      const answer = await host.callTool(holdTool, {
        serviceId: data.serviceId,
        resourceId: slot.resourceId,
        startsAt: slot.startsAt,
      });

      if (answer.isError) {
        status.textContent = textOf(answer) || labels.failed;
        setBusy(false);
        return;
      }

      status.textContent = labels.booked + " " + label(slot);
      await host.tell("The user booked " + slot.startsAt + " on resource " + slot.resourceId + " in the booking picker.");
    } catch {
      status.textContent = labels.failed;
      setBusy(false);
    }
  } }, labels.book);

  const setBusy = (busy) => {
    book.disabled = busy;
    for (const button of buttons.values()) button.disabled = busy;
  };

  const choose = (slot) => {
    chosen = slot;
    book.disabled = false;
    for (const [key, button] of buttons) button.setAttribute("aria-pressed", String(key === slot));
    status.textContent = canCall ? label(slot) : label(slot) + ". " + labels.chosen;
    if (!canCall) void host.tell("The user picked " + slot.startsAt + " on resource " + slot.resourceId + " in the booking picker. Nothing is booked yet.");
  };

  root.replaceChildren(
    el("h1", {}, labels.heading),
    ...(isCut(result) ? [el("p", { class: "notice" }, labels.incomplete)] : []),
    ...[...days].map(([date, slots]) => el("section", {},
      el("h2", {}, format(at(slots[0]), { dateStyle: "full" }) || date),
      el("ul", { class: "slots" }, slots.map((slot) => {
        const button = el("button", { type: "button", "aria-pressed": "false", onclick: () => choose(slot) }, format(at(slot), { timeStyle: "short" }));
        buttons.set(slot, button);
        return el("li", {}, button);
      })),
    )),
    el("div", { class: "actions" }, status, canCall ? book : undefined),
  );
};

host.onresult = show;
host.oncancel = () => root.replaceChildren(el("p", { class: "notice" }, labels.cancelled));
`;

/**
 * A picker for the free times of a service of the `bookings` block. The tool
 * returns `BookingPickerData`; the user picks a time, and the button calls
 * `holdTool`. On a host that does not pass tool calls on, the picker tells the
 * model which time was picked instead.
 */
export function bookingPickerView(options: BookingPickerOptions): UiView {
  const labels = { ...LABELS, ...options.labels };

  return blockView({
    name: options.name ?? "booking-picker",
    description: "The free times of a service, to book one.",
    html: viewDocument({
      title: labels.heading,
      ...(options.lang === undefined ? {} : { lang: options.lang }),
      css: CSS,
      config: { labels, holdTool: options.holdTool },
      script: SCRIPT,
    }),
  });
}
