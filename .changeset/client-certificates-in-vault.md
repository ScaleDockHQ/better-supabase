---
"better-supabase": minor
---

Client certificates with their private key (mTLS) can be kept in Vault.

With `blocks.credentials.options.certificates: true`, `vaultCredentials()` stores a PEM certificate and its key as one secret through `setClientCertificate`, after checking that the key belongs to the certificate. `getClientCertificate` is the only call that returns the key. `clientCertificates({ tenant, expiresBefore })` lists subject, issuer, serial number, fingerprint and validity without it, so you can warn before one expires. `getToken` and `verifyInbound` refuse a ref that names a certificate.

The option adds the table `credential_certificates` and two functions only the service role may call. Without it nothing changes.
