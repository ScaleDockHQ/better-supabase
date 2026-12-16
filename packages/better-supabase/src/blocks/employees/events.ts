import type {
  EmployeeEventData,
  StatusChangedEventData,
} from "../../core/block-events.ts";
import type { Events } from "../../core/event-map.ts";

import { defineEvents, event } from "../../core/event-map.ts";

/** The data of `employee.status_changed`. */
export interface EmployeeStatusChangedEventData extends StatusChangedEventData {
  /** The employee's user, or `null` without an account. */
  readonly userId: string | null;
}

/** The events of the `employees` block: type to data. */
export type EmployeesEvents = {
  readonly "employee.created": EmployeeEventData;
  readonly "employee.updated": EmployeeEventData;
  readonly "employee.offboarded": EmployeeEventData;
  readonly "employee.manager_changed": EmployeeEventData;
  readonly "employee.purged": EmployeeEventData;
  readonly "employee.status_changed": EmployeeStatusChangedEventData;
};

/** The `employees` block's event types, for its manifest and `onBlockEvent`. */
export const employeesEvents: Events<EmployeesEvents> = defineEvents({
  "employee.created": event<EmployeeEventData>(),
  "employee.updated": event<EmployeeEventData>(),
  "employee.offboarded": event<EmployeeEventData>(),
  "employee.manager_changed": event<EmployeeEventData>(),
  "employee.purged": event<EmployeeEventData>(),
  "employee.status_changed": event<EmployeeStatusChangedEventData>(),
});
