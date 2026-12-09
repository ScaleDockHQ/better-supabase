---
"better-supabase": minor
---

`authErrorKind` adds the kind `"email-delivery"` for an email Auth could not send, such as its "Error sending confirmation email" answer to a sign-up whose Send Email hook fails. The Next.js auth flows that send email (`signUp`, `signInWithOtp`, `resend` and password reset) return that failure, and a Send Email hook error on those calls (a `hook_*` code whose message names that hook; other hooks' errors keep their kind), as a `network` error with the code `email_delivery_failed`, which `authErrorKind` reads as `"email-delivery"`. Before, both came back as a generic error.
