export type Fixture = Readonly<Record<string, unknown>>;

// Hand-written from the shapes in https://docs.mollie.com/reference/create-payment.
export const open: Fixture = {
  resource: "payment",
  id: "tr_open1",
  status: "open",
  amount: { currency: "EUR", value: "25.00" },
  description: "Order 1",
  metadata: { better_supabase_reference: "order-1", note: "x" },
  createdAt: "2026-12-01T10:00:00+00:00",
  _links: {
    checkout: { href: "https://www.mollie.com/checkout/select-method/open1" },
  },
};

export const paid: Fixture = {
  ...open,
  id: "tr_paid1",
  status: "paid",
  paidAt: "2026-12-01T10:05:00+00:00",
  amountRefunded: { currency: "EUR", value: "5.00" },
  _links: {},
  _embedded: {
    refunds: [
      {
        id: "re_1",
        status: "refunded",
        amount: { currency: "EUR", value: "5.00" },
        createdAt: "2026-12-02T09:00:00+00:00",
      },
      {
        id: "re_2",
        status: "pending",
        amount: { currency: "EUR", value: "1.00" },
      },
    ],
    chargebacks: [
      {
        id: "chb_1",
        amount: { currency: "EUR", value: "25.00" },
        reason: { code: "MD06", description: "Refund requested by customer" },
        createdAt: "2026-12-03T09:00:00+00:00",
      },
    ],
  },
};

export const failedSepa: Fixture = {
  ...open,
  id: "tr_failed1",
  status: "failed",
  failedAt: "2026-12-05T08:00:00+00:00",
  sequenceType: "recurring",
  details: { bankReasonCode: "AM04" },
  _links: {},
};

export const refund: Fixture = {
  resource: "refund",
  id: "re_9",
  status: "queued",
  amount: { currency: "EUR", value: "10.00" },
};

export const mandate: Fixture = {
  resource: "mandate",
  id: "mdt_1",
  status: "valid",
  method: "directdebit",
  details: { consumerName: "A. Jansen", consumerAccount: "NL55INGB0000000000" },
  mandateReference: "MNDT-1",
  signatureDate: "2026-12-01",
  createdAt: "2026-12-01T10:00:00+00:00",
};

export const cardMandate: Fixture = {
  resource: "mandate",
  id: "mdt_2",
  status: "valid",
  method: "creditcard",
  details: {
    cardLabel: "Visa",
    cardNumber: "6787",
    cardExpiryDate: "2027-05-31",
  },
  createdAt: "2026-12-02T10:00:00+00:00",
};
