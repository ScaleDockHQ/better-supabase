# 1436: State VAT-inclusive invoices net and bill later charges as debit notes

- Status: accepted
- Date: 2026-12-15
- Summary: `toUbl` converts gross lines to net per line, puts a per-group rounding cent on a line instead of BT-114, and `toUblDebitNote` bills charges added after issue as a `383` debit note

## Context

The invoices block stores prices that include VAT when `pricesIncludeTax` is
set. It counts each line's VAT out of the gross amount, rounded on its own,
spreads the document discount over the VAT groups gross, and stores the gross
total. EN 16931 states net amounts: the line net amount (BT-131) and the net
price (BT-146) exclude VAT, the category taxable amounts (BT-116) are the line
net amounts less allowances plus charges (BR-CO-10, BR-CO-13 and the `-08`
rule of each category), and the total with VAT (BT-112) is the total without
VAT plus the VAT. Peppol BIS Billing 3.0 also checks each line: quantity times
net price over base quantity, plus charges, less allowances, is the line net
amount (`PEPPOL-EN16931-R120`). `toUbl` refused these invoices.

It also refused an invoice with charges added after issue, such as Dutch WIK
collection costs, and offered no way to send them.

## Decision

`toUbl` converts each gross line the way the block counts it: its net amount
is its gross amount less its own rounded VAT. The VAT per group is then the
block's stored VAT, the taxable amount the stored subtotal, and BT-112 the
stored gross total, all to the cent, with no rounding amount (BT-114). The
document discount stays the block's gross share per group and is stated net,
the share less the VAT in it. The net price is the net amount before the line
discount over the quantity, with up to four more decimals than the currency;
when the quantity doesn't divide it, the price is that amount for the whole
quantity, stated as the base quantity (BT-149), so R120 holds exactly. A line
discount is stated as a net amount without its gross percentage.

An app that stored the VAT rounded once per group has taxable amounts of the
gross amount less that VAT, which can differ by a cent or two from the sum of
the per-line net amounts. That residual goes onto the group's line with the
largest net amount (`allocate` in `src/e-invoicing/ubl.ts`).

`toUblDebitNote` writes charges added after issue as a document of their own:
a UBL `Invoice` with type code `383` (debit note, in the Peppol BIS 3.0 invoice
type code list) and a preceding invoice reference (BG-3, BT-25 and BT-26) to
the original. Each charge is a line, not subject to VAT (`O`) unless the caller
names a category. `toUbl` keeps refusing the original while it carries the
charges. `UblOptions.documentCharge` states chosen lines as document level
charges (BG-21) with a UNCL 7161 reason, and `discountReason` sets the UNCL
5189 reason of the discounts.

## Alternatives considered

- Put the residual in the rounding amount (BT-114). BT-114 sits after BT-112
  (BT-115 = BT-112 - BT-113 + BT-114), so BT-112 would differ from the stored
  gross total, and the taxable amounts would still have to equal the line sums
  (BR-S-08), so the stated subtotal would differ from the stored one. A cent on
  a line keeps every stated total equal to a stored one.
- Spread the residual over every line of the group. It changes more lines for
  the same cent and makes the lines harder to match with the stored ones.
- Round a unit net price to the cent and rely on R120's tolerance. It holds for
  small quantities only, and the stated price would not be the one the buyer
  can recompute. The base quantity states the price exactly.
- Add the charges to the original document. The original was issued and sent;
  changing it breaks the legal invoice. WIK costs are not subject to VAT, and a
  document with an `O` line can have no other category (BR-O-11).
- A credit note with a negative amount, or a corrective invoice (`384`). Both
  restate the original; a debit note adds to it, which is what a later charge
  does.

## Consequences

Gross invoices from the block are written without any rounding amount, and the
offline validator passes them. A receiver that books only commercial invoices
can get `typeCode: "380"`. The debit note needs its own number from the
seller's sequence, which the caller passes; the invoices block doesn't number
it. The block's early-payment credit restriction (`credit_restriction_bps`)
still makes `toUbl` refuse the invoice when it changes the stored VAT, as
before.
