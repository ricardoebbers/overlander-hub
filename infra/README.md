# infra

The server runs on Fly.io ([ADR 0002](../docs/adr/0002-deploy-on-fly.md)); the car's devices are provisioned with Ansible.

| Folder | Tool | Covers |
| --- | --- | --- |
| `fly/` | Fly.io (one toml per app) | Phoenix server (`server.toml`), later the video relay |
| `tofu/` | OpenTofu | DNS (what Fly does not manage); object storage is Tigris through Fly ([ADR 0005](../docs/adr/0005-database-backup-to-tigris.md)) |
| `ansible/` | Ansible | One playbook per device role: `pi.yml` (the MacBook's comes with #28) |

Secrets live in the owner's password manager and are copied to Fly secrets or to the device by Ansible; nothing secret is committed, encrypted or not ([ADR 0003](../docs/adr/0003-secrets-in-a-password-manager.md)).

## Server on Fly.io

App `overlander-hub` in `gru`, public at `https://overlander-hub.fly.dev`, with a Fly Managed Postgres cluster (Developer plan) in the same organization.

**App settings in the Fly dashboard** (Settings → GitHub repository): working directory empty (the build needs `contracts/` from the repository root), config path `infra/fly/server.toml`, **Deploy on push off** (CI deploys instead; Fly's own option does not document whether it waits for CI).

**Deploy:** every push to `main` that touches the server's area (`server/`, `contracts/`, `infra/fly/server.toml` or `ci.yml`, as `.github/scripts/changed-areas.sh` decides) and whose `ci` jobs pass (hygiene, server, hub, image, replay) is deployed by the `deploy` job in `.github/workflows/ci.yml` (`flyctl deploy --remote-only --config infra/fly/server.toml`). Deploys run one at a time, and a push whose jobs fail deploys nothing. The browser journeys (`e2e.yml`) do not gate it: they ran as the PR's required `browser` check. Docs-only and hub-only pushes deploy nothing. flyctl is pinned in the job (`version:`); bump it on purpose. The Deploy button in the dashboard does the same by hand. Either way Fly builds `server/Dockerfile`, runs `/app/bin/migrate` as the release command, and switches traffic once `GET /sign-in` answers 200. Keep one machine: the autostart ticker must not run twice. Fly may create two machines on the first deploy, so check the Machines page afterwards and run `fly scale count 1 -a overlander-hub` if needed.

**Rollback:** redeploy the previous release's image, which `fly releases --image -a overlander-hub` lists: `fly deploy --image <that image> --config infra/fly/server.toml`. Migrations are not rolled back; a release that needs a down migration is fixed forward.

### Secrets

Non-secret settings (`PHX_HOST`, `PORT`, `ECTO_IPV6`, `POOL_SIZE`) are in `server.toml`. `BACKUP_RETENTION_DAYS` (days a database backup is kept, 90 when unset, never less than 30; see [Database backups](#database-backups)) goes there too if the owner wants another number. Secrets are set in the app's Secrets page (or `fly secrets set`) and kept in the password manager:

| Secret | How to create or restore it | Rotating it |
| --- | --- | --- |
| `DATABASE_URL` | Attach the Postgres cluster to the app (Postgres → Connect, or `fly mpg attach`); on the Developer plan it is the direct URL | Reset the user's password in the cluster, attach again |
| `SECRET_KEY_BASE` | `mix phx.gen.secret` (or `openssl rand -base64 48`) | Set a new one; everyone signs in again |
| `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_ENDPOINT_URL_S3`, `BUCKET_NAME` | Set by `fly storage create` (see [Database backups](#database-backups)) | A new access key for the bucket in the Tigris console (`fly storage dashboard <bucket>`), then `fly secrets set` both keys |
| `BACKUP_RECIPIENT_CERT` | The public half of the backup key pair (see [Database backups](#database-backups)); not secret, kept with the private key | A new key pair: dumps made before stay readable only with the old private key, so keep it too |
| `PUSHOVER_APP_TOKEN` | Create an application at pushover.net (Your Applications → Create an Application/API Token) and copy its API token. Each person then gives their own user key on `/account` and confirms it with the code it receives | Regenerate the token on the application's page at pushover.net and set the new one; people's confirmed keys stay valid. Without it the app sends no notifications and `/account` says Pushover is not set up |
| `TELEGRAM_BOT_TOKEN` | In Telegram, talk to @BotFather: `/newbot`, give the bot a name and a username ending in `bot`, and copy the token it answers with into the secret. Leave the bot without a webhook (the server reads its messages with `getUpdates`, which a webhook disables). Each person then links their chat on `/account` by sending the bot the code shown there | `/revoke` in BotFather (choose the bot) gives a new token; set it. Linked chats stay valid, since they belong to the same bot. Without it `/account` does not offer Telegram, and alerts to chats already linked fail with "TELEGRAM_BOT_TOKEN is not set" in the delivery log |

CI's deploy token is a GitHub secret, not a Fly one, and is not kept in the password manager:

| Secret | How to create it | Rotating or revoking it |
| --- | --- | --- |
| `FLY_API_TOKEN` (GitHub, environment `production`) | `fly tokens create deploy -a overlander-hub --expiry 8760h`, pasted into GitHub → Settings → Environments → `production` → Environment secrets. Create the environment first, with Deployment branches set to `main` only, so no other branch's workflow can read the token | Create a new one and replace the secret, then `fly tokens list -a overlander-hub` and `fly tokens revoke <id>` for the old one. When it expires, deploys fail until it is replaced |

The hub's ingest token is not a Fly secret either: `make pi` creates one on the server for each Pi it provisions (see below), and the server keeps only its hash.

The phone's ingest token is not one either. The owner creates it by hand, from a machine with `fly` logged in:

```sh
fly ssh console -a overlander-hub -C "/app/bin/ingest_token iphone-1"
```

It prints the token once, on one line; the server keeps only its hash. It also revokes every earlier token of `iphone-1`, so the same command replaces a lost or leaked one: the phone then needs the new token. In the Overland app, set the receiver endpoint to `https://overlander-hub.fly.dev/api/overland?token=<token>` (the server also takes the token as `Authorization: Bearer <token>`). The endpoint only answers `POST`, so opening it in a browser shows "not found"; to test a token without the phone, `curl -X POST -H 'content-type: application/json' -d '{"locations":[]}' '<the URL above>'` answers `{"result":"ok"}`, or 401 when the token is wrong or revoked. To check, start tracking and watch `fly logs -a overlander-hub` for `overland: iphone-1 sent N points`; the phone tile on `/health` turns green. A 401 in the log means the token is wrong or revoked.

Restoring the app from nothing: create it, link the repository with the settings above, attach the cluster, set `SECRET_KEY_BASE` from the password manager, create a new deploy token for CI (above), press Deploy. To bring the data back, restore the latest backup into the new cluster (below).

### Database backups

Besides Managed Postgres's own backup (kept one day on the Developer plan), the app makes one encrypted `pg_dump` a day and keeps it in a Tigris bucket ([ADR 0005](../docs/adr/0005-database-backup-to-tigris.md), `Overlander.Backup`). Once an hour it checks whether the bucket has today's (UTC) object, `YYYY-MM-DD.dump.cms`, and makes it if not; a day's object is never overwritten. The dump is encrypted with `openssl cms` for the owner's certificate before it leaves the machine, so only the private key, which never goes to Fly or Tigris, reads it.

**Retention.** Once today's backup is in the bucket, each hourly check deletes the backups more than `BACKUP_RETENTION_DAYS` days old (90 when unset; set it in `server.toml`'s `[env]` to change it; a value under 30 counts as 30, because a trip can last weeks, and logs `database backup retention of N days is under the minimum, keeping 30` every hour), except the 7 newest, which stay however old: if backups stop for longer than the retention, the last ones are still there. Only objects named exactly `YYYY-MM-DD.dump.cms` are ever deleted, so anything else put in the bucket stays. A day whose backup failed deletes nothing. A value that is not a positive whole number deletes nothing and logs `database backup expiry failed: …` every hour; each deletion logs `database backup YYYY-MM-DD.dump.cms expired`. No bucket lifecycle rule is set: Tigris's expire objects by age alone, which would also delete the last backups once backups stopped.

**Set up once** (owner, on the laptop):

1. Create the key pair. The private key is the only way to read any backup: store both files in the password manager entry "Overlander backup key", then delete them from the disk.

   ```sh
   openssl req -x509 -newkey rsa:4096 -nodes -subj /CN=overlander-backup -days 36500 \
     -keyout backup-key.pem -out backup-cert.pem
   ```

2. Give the app the certificate (the public half): `fly secrets set BACKUP_RECIPIENT_CERT="$(cat backup-cert.pem)" -a overlander-hub`.
3. Create the bucket, private: `fly storage create -a overlander-hub -n <bucket name>`. It sets `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_ENDPOINT_URL_S3` and `BUCKET_NAME` on the app and restarts it; copy the printed credentials to the password manager.
4. Check: within a minute of the restart `/health` says the database backup is up to date with today's (UTC) date, and `fly logs -a overlander-hub` shows `database backup YYYY-MM-DD.dump.cms uploaded`. When an attempt fails, `/health` turns the backup line yellow and shows the same error as the log's `database backup failed: …` (a missing setting, the bucket refusing, `pg_dump` older than the server: the image has PostgreSQL 17's); it turns red when neither today nor yesterday has a backup. After a restart the board knows only what the ticker has seen since, so it says "checking" until the first attempt ends.

   If it keeps saying `settings missing: bucket_url, access_key_id, secret_access_key` although `fly secrets list` shows the bucket's variables as Deployed, check whether they reached the machine: `fly ssh console -a overlander-hub -C "printenv BUCKET_NAME"` prints nothing when they did not (seen once, with neither `fly apps restart` nor `fly secrets deploy` helping). Set them again by hand, with the values `fly storage create` printed: `fly secrets unset --stage -a overlander-hub BUCKET_NAME AWS_ENDPOINT_URL_S3 AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_REGION`, then `fly secrets set -a overlander-hub BUCKET_NAME=… AWS_ENDPOINT_URL_S3=… AWS_ACCESS_KEY_ID=… AWS_SECRET_ACCESS_KEY=… AWS_REGION=auto`. Lost the keys? `fly storage dashboard <bucket name>` creates a new access key for the bucket.

**Check that a backup restores** (laptop with Docker and OpenSSL 3; nothing in production changes). After a deploy that adds a migration, and now and then, download a day's object (step 1 below) and run `scripts/backup-restore-test.sh YYYY-MM-DD.dump.cms op://VAULT/ITEM/backup-key.pem` (a 1Password reference, read with the `op` CLI so the key never lands on disk; a path to `backup-key.pem` works too). It decrypts the dump, restores it into a throwaway PostgreSQL 17 container and prints the newest migration and the main tables' row counts, then removes the container and the decrypted file, also when a step fails. Compare them with the app: the newest migration deployed by that day, and the trips on `/trips` as of the backup's time (00:00 UTC onwards). CI runs it against a made-up backup (`scripts/backup-restore-test.test.sh`).

**Restore into a fresh database** (laptop with OpenSSL 3 and the PostgreSQL client tools of the new cluster's major version; on macOS e.g. `brew install openssl@3 postgresql@17`, since the system's LibreSSL may lack `cms`). `server/test/overlander/backup_test.exs` runs steps 2 and 4 against a fresh local database in CI.

1. Download the day's object: `fly storage dashboard <bucket name>` opens the Tigris console, which downloads it (any S3 client with the bucket's keys works too).
2. Decrypt it with the private key from the password manager (decryption holds the file in memory, about three times its size):

   ```sh
   openssl cms -decrypt -binary -inform DER -inkey backup-key.pem -in YYYY-MM-DD.dump.cms -out db.dump
   ```

3. Get an empty database on PostgreSQL 17 or newer (the dumps come from the image's `pg_dump` 17; `pg_restore` cannot restore them into an older server): a new cluster (`fly mpg create`) or a new database in the current one (`fly mpg databases create`). In another terminal, `fly mpg proxy <cluster id>` makes it reachable on `localhost:16380`.
4. Restore:

   ```sh
   pg_restore --no-owner --no-privileges --exit-on-error \
     --dbname "postgresql://USER:PASSWORD@localhost:16380/DATABASE" db.dump
   ```

5. Point the app at it: `fly mpg attach` for a new cluster, or `fly secrets set DATABASE_URL=…` for a new database; the app restarts on the restored data.
6. Delete `db.dump`, the downloaded file and `backup-key.pem` from the laptop.

## The Pi

`make pi HOST=<name>` turns a Pi with a fresh Raspberry Pi OS Lite (64-bit) into the car's hub ([`ansible/pi.yml`](ansible/pi.yml)). Run it from the laptop again whenever the hub or its settings change; a run with nothing to change changes nothing.

**Once on the laptop:** `ansible-core` (`pipx install ansible-core` or `brew install ansible`), and `fly auth login` with access to the app.

**Flash the card** with Raspberry Pi Imager: Raspberry Pi OS Lite (64-bit), the current one (Debian 13 "trixie"), not Legacy (the playbook checks); in its settings, the host name is the hub's device id (e.g. `pi4-a`: lowercase letters, digits, `-`, `_`, as in the contract), a user with your SSH public key, password login off, and a network it shares with the laptop, which reaches it as `<host name>.local`. Then:

```sh
make pi HOST=pi4-a.local                     # the latest hub release
make pi HOST=pi4-a.local VERSION=hub-v0.1.0  # a given release (rollback)
```

A run without `VERSION` installs the latest release, so after a rollback keep passing `VERSION` until a fixed release is tagged. `HOST` may also be an IP address or an SSH alias; the device id is always the host name set in Imager.

What it does:

- Installs the hub release that CI built for arm64 (`hub-aarch64.tar.gz` from the repository's GitHub releases) in `/opt/hub`, under a `hub` system user, with the outbox in `/var/lib/hub` (the `hub_data_dir` variable until the storage is chosen, #22).
- If the Pi has no ingest token yet (`/etc/hub/token.env`), creates one on the server (`fly ssh console … /app/bin/ingest_token <device>`), which also revokes every other token of that device, such as the one on the card this one replaces. The token is written to that root-only file and never printed. To rotate it, delete the file and run `make pi` again.
- Writes the settings to `/etc/hub/hub.env` (device id, `wss://overlander-hub.fly.dev/hub/websocket`, data directory) and runs the hub as the `hub` systemd service: started on boot without waiting for the network, restarted 5 s after it stops for any reason.
- Turns on the hardware watchdog: systemd feeds it, and a Pi that hangs for 15 s reboots.
- The release runs without Erlang distribution, so nothing listens on the car's network; `bin/hub remote` does not work. Logs: `journalctl -u hub`.

Override a setting for one run with `-e`, e.g. `ansible-playbook -i 'pi4-a.local,' infra/ansible/pi.yml -e hub_device=pi4-b`.

**Publishing a hub release:** push a tag `hub-vX.Y.Z` on `main`. The `hub-release` workflow builds `hub/Dockerfile` on an arm64 runner, checks that the release starts on Debian with only the packages `pi.yml` installs, and attaches `hub-aarch64.tar.gz` to a GitHub release of that name. Pull requests that touch the hub run the same build and check, without publishing.

**Reinstall from zero:** flash a card as above, forget the old card's SSH host key (`ssh-keygen -R pi4-a.local`), and run `make pi`. The new card starts a new `stream` with `seq` back at 0, which the server keeps apart from the old card's readings; readings still in the old card's outbox are lost unless that card is read.

