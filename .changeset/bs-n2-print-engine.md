---
"better-supabase": minor
---

New `print-formats` block: a PDF print engine with a letterhead per legal entity and a print format per document type, entity and locale. `createPrinter` lays a document out on its letterhead, renders it through a `PdfRenderer` port (adapters for a headless browser, React PDF and a PDF service are typed structurally, so the core adds no dependency) and records the SHA-256 of the HTML and the PDF with the format and letterhead as they were. A document that was printed before prints again from its first letterhead, so editing a letterhead never changes an issued PDF.
