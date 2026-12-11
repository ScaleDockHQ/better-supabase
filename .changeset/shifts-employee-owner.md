---
"better-supabase": minor
---

The shifts block takes `owner: "employee"`, so assignments and availability point at an employee and staff without an account get shifts too.

The assignment and availability types now have `userId` and `employeeId` as optional fields, since only one of them is set. Code that reads `userId` should handle a missing value.
