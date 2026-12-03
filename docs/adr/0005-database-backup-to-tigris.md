# 5. Back up the database daily to Tigris, encrypted for a key kept off Fly

Date: 2026-12-02

## Status

Accepted (#30). Chooses the object storage that [ADR 0002](0002-deploy-on-fly.md) left open for backups, and adds the backup key to the secrets of [ADR 0003](0003-secrets-in-a-password-manager.md).

## Context

The database is Fly Managed Postgres on the Developer plan, which keeps one daily backup for one day (ADR 0002). The project needs its own daily dump, kept longer, that does not depend on the database host's snapshots, and a restore that has actually been run.

Constraints:

- The repository is public and the dump holds everything the server knows, so whoever reads the bucket must not be able to read the dump. Fly secrets are readable by anyone with deploy or SSH access to the app (ADR 0003), so a key stored there would not protect old dumps from a Fly leak either.
- The server image is Debian slim with `openssl` and no HTTP client tool. The server's Elixir dependencies have no HTTP client (Req is not installed) and no S3 library; adding one needs the owner's approval.
- One maintainer, one app machine (the trip autostart ticker must not run twice).

## Decision

- **Storage: Tigris through Fly** (`fly storage create`), chosen by the owner. One command creates a private bucket and sets `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_ENDPOINT_URL_S3` and `BUCKET_NAME` as app secrets; it is billed with the Fly account and needs no other vendor account. R2 and B2 would put the copy with another vendor but need their own account and credentials copied by hand.
- **Dump:** `pg_dump --format=custom` (compressed, restored with `pg_restore`), run by the app itself. The runtime image gains `postgresql-client` (Debian's, version 17), which must be at least as new as the cluster's PostgreSQL.
- **Encryption before upload:** `openssl cms -encrypt -stream -aes-256-gcm` for the owner's RSA certificate (OAEP). Fly holds only the certificate (`BACKUP_RECIPIENT_CERT`, which is public); the private key lives only in the owner's password manager. A leak of Tigris, of Fly's secrets, or of both exposes no dump. GCM makes a tampered file fail to decrypt. `openssl` is already in the image, CMS is a standard format any OpenSSL 3 decrypts, and `-stream` keeps memory flat whatever the dump's size.
- **Upload:** a plain S3 `PUT` signed with AWS Signature Version 4 (about 40 lines over `:crypto`) sent with OTP's `:httpc`, streamed from disk. No new dependency. The signer is tested against AWS's published examples.
- **Schedule:** `Overlander.Backup`, a ticker in the app like `Trips.Autostart`. Once an hour it asks the bucket whether today's (UTC) object `YYYY-MM-DD.dump.cms` exists and makes it if not. A deploy, a restart or a failed attempt only delays the day's backup by up to an hour, and a day's object is never overwritten (a bad deploy cannot replace the morning's good dump).
- **Restore:** documented in `infra/README.md` and run on every CI build: `server/test/overlander/backup_test.exs` dumps the test database through the same code, uploads to a fake bucket, decrypts what arrived and restores it into a fresh database.

Weighed and not chosen:

| Option | Why not |
| --- | --- |
| Fly scheduled machine (`fly machine run --schedule daily`) | A second machine created and updated by hand outside `fly deploy`; the in-app ticker needs no extra machine |
| GitHub Actions `schedule` | The database is only on Fly's private network: CI would need a token that can proxy into it and the database URL; scheduled workflows stop after 60 days without repository activity |
| Symmetric key as a Fly secret (`openssl enc`) | Anyone who reads Fly's secrets could decrypt every dump |
| `age` or `gpg` | Not in the image; `openssl cms` does the same with what is there |
| Encrypting in Erlang (`:crypto`, `:public_key`) | An own file format, and restoring would need this app's code |

## Consequences

- Nothing is backed up until the owner creates the key and the bucket (`infra/README.md`); until then the app logs, every hour, which settings are missing.
- Losing the private key makes every backup unreadable: it is kept in the password manager like the other secrets, and it is the only secret there that cannot be regenerated.
- The copy is with Fly's storage partner, under the same Fly account: it survives losing the database, not losing the account.
- Objects were kept forever until #77: backups more than `BACKUP_RETENTION_DAYS` (90 by default, at least 30) days old are deleted, except the 7 newest (infra/README.md, Retention).
- A failed backup shows in the app's log and, since #76, on `/health` (yellow when the day's attempt failed, red when neither today nor yesterday has a backup).
- `pg_dump` must be at least as new as the cluster and `pg_restore`'s target at least as new as the dump: a cluster on PostgreSQL 18 needs a newer `pg_dump` than Debian trixie's 17, and a restore needs a 17+ server.
