# 1467: Write invoices whose totals round per VAT group

- Status: accepted
- Date: 2026-12-27
- Summary: `toUbl` takes `rounding: { per: "vat-group" }` and puts the cents the rounded lines miss on the largest line of each VAT group

## Context

`toUbl` counts an invoice the way the invoices block does: it rounds each line's
amount and sums the rounded amounts. An app with its own totals can sum the
unrounded amounts per rate and round once. A line of 12.50 less 5% is then 11.88
in the subtotal and 11.87 on the line, and three lines of 0.3333 at 10.00 are
10.00 against 9.99. `toUbl` threw for such an invoice.

EN 16931 has no room for the difference: the line net amounts add up to the line
total (BR-CO-10) and to the taxable amount of their group (BR-S-08 and the other
`-08` rules). When the lines add up to less than the subtotal, no allowance can
repair it. ADR 1436 already puts such a cent on a line for gross invoices.

## Decision

`UblOptions.rounding` is `{ per: "vat-group" }`. `roundPerGroup` in
`src/e-invoicing/ubl-rounding.ts` brings the lines of each category and rate to their
exact sum, rounded half away from zero, before the groups, the VAT and the
checks are counted. Everything after it, CII included, reads those lines.

The cents go onto the line that is largest in the direction of the group's sum,
so a deposit deduction keeps the amount of the deposit invoice. A line gives up
no more than it has, because a negative price breaks BR-27, and the next largest
line gives the rest. On a net invoice, a line with a discount states them in its
allowance, and other lines in their price, with the base quantity of ADR 1436.
Both hold `PEPPOL-EN16931-R120` without its tolerance beyond the half cent the
list amount rounds, and the percentage goes when `PEPPOL-EN16931-R040` would no
longer hold.

`rounding.documentDiscount` takes the discount on the whole invoice as a
percentage, an amount or both. The app rounds each group after the discount. A
discount total in whole cents doesn't say in which group a cent went, and in a
simulation of a percentage over two and three rates the VAT differed for 3% and
5% of the invoices.

## Alternatives considered

- Accept a subtotal within some cents of the lines. The document would break
  BR-CO-10 or state a subtotal the invoice doesn't have.
- Detect the rounding from the stored subtotal. An invoice with an error of a
  cent would then pass as one rounded another way.
- Put the difference in a document allowance or charge. It states a discount or
  a charge nobody agreed, and an allowance can't be negative.
- Leave the price alone and rely on the 0.02 tolerance of R120. A group of many
  lines misses more cents than that.
- Take the taxable amount and VAT per group from the caller. The lines would no
  longer prove the spread of the discount.

## Consequences

The caller's totals stay the proof: the subtotal, tax and total are compared as
before, and a document whose lines miss no cents has the same bytes. The price
of one line can differ from the price the seller agreed, which the base quantity
makes visible. A line whose stored VAT is fixed, such as a deposit with the VAT
of its own invoice, still counts at its rate, so a stored tax that differs by
that cent is refused.
