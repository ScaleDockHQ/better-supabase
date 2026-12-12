import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

export type CallDirection = "in" | "out";

export type CallStatus =
  | "ringing"
  | "in_progress"
  | "completed"
  | "missed"
  | "busy"
  | "failed"
  | "voicemail"
  | "cancelled";

/** A call as its events carry it. The record is the one the call is linked to. */
export interface CallEventData {
  readonly organizationId: string;
  readonly id: string;
  readonly direction: CallDirection;
  readonly status: CallStatus;
  readonly fromNumber: string;
  readonly toNumber: string;
  readonly durationSeconds: number | null;
  /** The linked record's type, or null for a call no record matched. */
  readonly subjectType: string | null;
  readonly subjectId: string | null;
}

/** A phone number as its events carry it. */
export interface PhoneNumberEventData {
  readonly organizationId: string;
  readonly id: string;
  readonly e164: string;
  readonly label: string | null;
  readonly provider: string;
  readonly recordingMode: "off" | "consent" | "always";
  readonly status: "active" | "disabled";
}

export type TelephonyEvents = {
  readonly "call.started": CallEventData;
  readonly "call.completed": CallEventData;
  readonly "call.missed": CallEventData;
  readonly "call.linked": CallEventData;
  readonly "phone_number.created": PhoneNumberEventData;
  readonly "phone_number.updated": PhoneNumberEventData;
  readonly "phone_number.deleted": PhoneNumberEventData;
};

/** The `telephony` block's events (ADR 1376). */
export const telephonyEvents: Events<TelephonyEvents> = defineEvents({
  "call.started": event<CallEventData>(),
  "call.completed": event<CallEventData>(),
  "call.missed": event<CallEventData>(),
  "call.linked": event<CallEventData>(),
  "phone_number.created": event<PhoneNumberEventData>(),
  "phone_number.updated": event<PhoneNumberEventData>(),
  "phone_number.deleted": event<PhoneNumberEventData>(),
});
