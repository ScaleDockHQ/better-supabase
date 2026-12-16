import { X509Certificate } from "node:crypto";
import { describe, expect, it } from "vitest";

import { parseClientCertificate } from "../../src/credentials/x509.ts";
import { testCertificate } from "./client-certificate.ts";

describe("parseClientCertificate", () => {
  it.each(["rsa", "P-256", "P-384", "Ed25519"] as const)(
    "reads a certificate with a %s key",
    async (type) => {
      const { certificate, privateKey } = await testCertificate(type);
      const read = await parseClientCertificate(certificate, privateKey);

      if (!read.ok) {
        throw new Error(read.error.message);
      }

      const node = new X509Certificate(certificate);

      expect(read.data).toMatchObject({
        subject: String.raw`CN=client, O=Acme\, Inc`,
        issuer: String.raw`CN=ca, O=Acme\, Inc`,
        serialNumber: node.serialNumber,
        fingerprint: node.fingerprint256.replaceAll(":", ""),
      });
      expect(read.data.validFrom.toString()).toBe("2026-01-01T00:00:00Z");
      expect(read.data.validTo.toString()).toBe("2028-01-31T23:59:59Z");
    },
  );

  it("refuses what is no certificate, no usable key or another key", async () => {
    const own = await testCertificate();
    const other = await testCertificate();
    const ed = await testCertificate("Ed25519");

    const damaged = own.certificate.replace(/\n.{40}/u, `\n${"A".repeat(40)}`);

    const cases: readonly (readonly [string, string, RegExp])[] = [
      ["nope", own.privateKey, /PEM certificate/u],
      [damaged, own.privateKey, /can't be read/u],
      [
        own.certificate,
        own.privateKey.replaceAll("PRIVATE KEY", "ENCRYPTED PRIVATE KEY"),
        /unencrypted PKCS #8/u,
      ],
      [own.certificate, other.privateKey, /does not belong/u],
      [own.certificate, ed.privateKey, /does not belong/u],
    ];

    for (const [certificate, privateKey, message] of cases) {
      const read = await parseClientCertificate(certificate, privateKey);

      expect(read).toMatchObject({
        ok: false,
        error: {
          message: expect.stringMatching(message) as string,
          hint: "CREDENTIAL_CERTIFICATE_INVALID",
        },
      });
    }
  });
});
