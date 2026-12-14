import {
  closeDayChecklist,
  planKioskTap,
} from "better-supabase/blocks/attendance";

/** What a tap on the shop tablet does for somebody who may be clocked in. */
export function tablet(userId: string, photoPath: string, clockedIn: boolean) {
  return planKioskTap({
    userId,
    deviceId: "shop-tablet",
    photoPath,
    clockedIn,
  });
}

/** Whether the day can be closed before the payroll run. */
export function readyForPayroll(
  records: Parameters<typeof closeDayChecklist>[0]["records"],
) {
  return closeDayChecklist({ records }).canClose;
}
