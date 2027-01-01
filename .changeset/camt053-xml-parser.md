---
"better-supabase": patch
---

`parseCamt053`, `parseBankStatementFile` and `syncDelivery` of the banking block take an `xmlParser` option, like the e-invoicing readers. A bundled app, such as a Next.js server build, could not read camt.053 files: the bundler leaves out `fast-xml-parser` because it is loaded at run time. Import the package in your app and pass it:

```ts
import * as xmlParser from "fast-xml-parser";

const statements = await parseCamt053(xml, { xmlParser });
```

`parseCamt053` now refuses a file with a document type declaration and a file longer than 32 million characters, as the e-invoicing readers do.
