import { describe, expect, it } from "vitest";

import {
  eventJsonLd,
  reservationJsonLd,
} from "../../../src/blocks/calendar/json-ld.ts";
import { jsonLdScript } from "../../../src/blocks/content/json-ld.ts";

const at = (text: string): Temporal.Instant => Temporal.Instant.from(text);

describe("eventJsonLd", () => {
  it("writes dates with the zone's offset and the attendance mode", () => {
    expect(
      eventJsonLd({
        name: "Open day",
        startsAt: at("2027-03-27T09:00:00Z"),
        endsAt: at("2027-03-27T15:00:00Z"),
        tz: "Europe/Amsterdam",
        location: {
          name: "Depot",
          address: "Main St 1",
          url: "https://x.test/live",
        },
        organizer: "Acme",
      }),
    ).toEqual({
      "@context": "https://schema.org",
      "@type": "Event",
      name: "Open day",
      startDate: "2027-03-27T10:00:00+01:00",
      endDate: "2027-03-27T16:00:00+01:00",
      eventStatus: "https://schema.org/EventScheduled",
      eventAttendanceMode: "https://schema.org/MixedEventAttendanceMode",
      location: [
        { "@type": "Place", name: "Depot", address: "Main St 1" },
        { "@type": "VirtualLocation", url: "https://x.test/live" },
      ],
      organizer: { "@type": "Organization", name: "Acme" },
    });
  });

  it("writes an all-day event's last day and a rescheduled start", () => {
    const data = eventJsonLd({
      name: "Fair",
      startsAt: at("2027-06-01T00:00:00Z"),
      endsAt: at("2027-06-03T00:00:00Z"),
      allDay: true,
      status: "rescheduled",
      previousStartsAt: at("2027-05-01T00:00:00Z"),
    });

    expect(data).toMatchObject({
      startDate: "2027-06-01",
      endDate: "2027-06-02",
      previousStartDate: "2027-05-01",
      eventStatus: "https://schema.org/EventRescheduled",
      eventAttendanceMode: "https://schema.org/OfflineEventAttendanceMode",
    });
    expect(data).not.toHaveProperty("location");
  });
});

describe("reservationJsonLd", () => {
  it("is an EventReservation for an event", () => {
    const data = reservationJsonLd({
      reservationId: "B-12",
      status: "confirmed",
      underName: "Jane Doe",
      reservationFor: {
        name: "Workshop </script>",
        startsAt: at("2027-03-27T09:00:00Z"),
      },
      bookingTime: at("2027-03-01T08:00:00Z"),
    });

    expect(data).toMatchObject({
      "@type": "EventReservation",
      reservationId: "B-12",
      reservationStatus: "https://schema.org/ReservationConfirmed",
      underName: { "@type": "Person", name: "Jane Doe" },
      reservationFor: {
        "@type": "Event",
        startDate: "2027-03-27T09:00:00+00:00",
      },
      bookingTime: "2027-03-01T08:00:00+00:00",
    });
    expect(jsonLdScript(data)).not.toContain("</script>");
  });

  it("is a Reservation for anything else", () => {
    expect(
      reservationJsonLd({
        reservationId: "R-1",
        status: "cancelled",
        underName: { "@type": "Person", name: "Sam", email: "sam@x.test" },
        reservationFor: { "@type": "Service", name: "Court 3" },
        provider: "Club",
      }),
    ).toEqual({
      "@context": "https://schema.org",
      "@type": "Reservation",
      reservationId: "R-1",
      reservationStatus: "https://schema.org/ReservationCancelled",
      underName: { "@type": "Person", name: "Sam", email: "sam@x.test" },
      reservationFor: { "@type": "Service", name: "Court 3" },
      provider: { "@type": "Organization", name: "Club" },
    });
  });

  it("names the reservation and its event after their pages", () => {
    expect(
      reservationJsonLd({
        reservationId: "B-12",
        status: "confirmed",
        underName: "Jane Doe",
        url: "https://site.example/bookings/b-12",
        reservationFor: {
          id: "https://site.example/#workshop",
          name: "Workshop",
          startsAt: at("2027-03-27T09:00:00Z"),
        },
      }),
    ).toMatchObject({
      "@id": "https://site.example/bookings/b-12#reservation",
      reservationFor: { "@id": "https://site.example/#workshop" },
    });
  });
});
