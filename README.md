# Private LibreChat on a Raspberry Pi

An ARM64, Bedrock-only LibreChat deployment for a 4 GB Raspberry Pi. The Pi OS
and boot partition remain unencrypted; only MongoDB is stored in a LUKS2
loopback volume. LibreChat, MongoDB, and the optional Actions runner discard
container logs.

> **Public repository warning:** Never commit `.env`, cloud credentials, private
> keys, runner tokens, WireGuard keys, passwords, account identifiers, or
> deployment-specific values. Enable GitHub Secret Scanning and Push Protection,
> protect `main`, and install the local hook in every clone.

## Architecture

```text
Client devices
      |
WireGuard VPN (recommended)
      |
      v
+------------ 4 GB Raspberry Pi ----------------------------------+
| Unencrypted Raspberry Pi OS                                       |
| - /var/log and /tmp on tmpfs; ZRAM instead of disk swap             |
| - pull-based, self-hosted GitHub Actions runner                    |
|                                                                    |
| LibreChat 127.0.0.1:3080 <-------> MongoDB                         |
|                                      |                             |
|                           /mnt/secure-chat/mongodb                 |
|                                      |                             |
|                       LUKS2 /opt/secure-chat.luks                  |
|                       (MongoDB only, never the OS)                  |
+-------------------------------------------------------------------+
      |
      | outbound Bedrock inference
      v
Amazon Bedrock
```

Only the loopback API port is published. Access it through a WireGuard VPN or a
local reverse proxy managed outside this repository. Do not bind it to
`0.0.0.0`. The stack contains only `api` and `mongodb`: no search, RAG, vector
database, file store, image generation, or Alpaca component.

## 1. Protect the public repository

On GitHub:

1. Enable **Settings > Code security > Secret scanning** and **Push protection**.
2. Protect `main` and require the Secret scanning workflow and reviews.
3. Restrict Actions permissions and workflow dispatch to administrators.
4. Do not allow public pull requests to run on self-hosted runners.

In every clone:

```bash
./scripts/install-git-hooks.sh
```

The hook rejects staged `.env` files, runner state, AWS access keys, and private
key blocks. The included gitleaks workflow scans pushes and pull requests.
Never force-add ignored files. A committed secret must be revoked and rotated;
deleting it from a later commit does not erase it from Git history or old CI logs.

## 2. Flash and harden Raspberry Pi OS

Flash official 64-bit Raspberry Pi OS Lite and configure SSH, a normal operator
account, and reliable time. Install Docker Engine and Compose v2, clone this
repository, and run:

```bash
sudo ./scripts/init-pi-host.sh
```

The script disables disk swap, configures ZRAM, mounts `/var/log` and `/tmp` on
bounded `tmpfs`, sets `vm.swappiness=10`, and verifies Docker. Reboot once:

```bash
findmnt /var/log /tmp
swapon --show
docker info
```

`/var/log` must show `tmpfs`, and no disk-backed swap file or partition should be
active. All containers use Docker's `none` log driver.

## 3. Create the Bedrock-only IAM user

Run AWS administration on a trusted workstation, not on the Pi:

```bash
aws sts get-caller-identity
BEDROCK_AWS_DEFAULT_REGION=YOUR_AWS_REGION ./infra/setup-bedrock-iam.sh
```

The script creates `librechat-bedrock-svc`, applies the inline policy, and creates
one key only when none exists. New secret material is printed once; AWS cannot
reveal an existing secret. Paste it only into the Pi's ignored `.env`.

The policy enumerates only the requested Bedrock operations and scopes resources
to Bedrock model and inference-profile ARNs. Enable only the required models in
Bedrock. Confirm that **Model Invocation Logging is OFF**. To remove the service
account:

```bash
./infra/cleanup-bedrock-iam.sh
```

## 4. Create the MongoDB-only LUKS2 volume

Run once:

```bash
sudo ./scripts/setup-luks-volume.sh
```

This creates a sparse 4 GB `/opt/secure-chat.luks`, formats it as LUKS2 and ext4,
opens it as `secure_chat`, and mounts it at `/mnt/secure-chat` with `noatime`.
Store the passphrase only in an offline recovery process. Never place it in this
repository, `.env`, a script, or GitHub Secrets.

After every reboot:

```bash
./scripts/unlock-chat.sh
```

The script refuses to start if the mount is not backed by the `secure_chat`
dm-crypt mapping. Before maintenance or shutdown:

```bash
./scripts/lock-chat.sh
```

## 5. Configure and deploy LibreChat

Create the local-only environment file:

```bash
cp .env.example .env
chmod 600 .env
openssl rand -hex 32
openssl rand -hex 32
openssl rand -hex 16
```

Use separate generated values for `JWT_SECRET`, `JWT_REFRESH_SECRET`,
`CREDS_KEY`, and `CREDS_IV`; the last command produces the 16-byte IV value.
Set the Bedrock region and service-account credentials. Set the two domain values
to the HTTPS origin used by the VPN or reverse proxy.

Start and inspect the stack:

```bash
./scripts/unlock-chat.sh
docker compose ps
```

The API is limited to 2 GB, its Node heap to 1.5 GB, and MongoDB to 900 MB.
MongoDB uses a 0.5 GB WiredTiger cache and 300-second checkpoint interval.
Create the first local administrator:

```bash
docker compose exec api npm run create-user
```

Keep `ALLOW_REGISTRATION=false`. After signing in, enroll a passkey and 2FA,
then enable `ENFORCE_TWO_FACTOR_AUTHENTICATION=true` locally once administrators
are ready. Verify uploads, search, image tools, agents/tools, public links, and
social login remain unavailable.

## 6. Install the pull-based GitHub Actions runner

Deployment has no `pull_request` trigger. Only a push to `main` or an authorized
manual dispatch can run on the Pi.

Generate a short-lived repository runner registration token in GitHub settings:

```bash
cp runner/.env.example runner/.env
chmod 600 runner/.env
```

Set `REPO_URL` and `RUNNER_TOKEN` only in `runner/.env`, then:

```bash
docker compose -f runner/docker-compose.runner.yml pull
docker compose -f runner/docker-compose.runner.yml up -d
```

The runner is capped at 512 MB and discards container logs. Its Docker socket can
control all host containers, so treat merged `main` as fully trusted and require
branch protection. Renew expired registration tokens instead of using a PAT.

Deployment validates YAML and Compose, confirms the encrypted mount before
starting containers, pulls and recreates the stack, and runs the verification
script as a hard gate.

## 7. Verify zero logs and test deletion

Run:

```bash
./scripts/verify-zero-logs.sh
./scripts/verify-zero-logs.sh --test-delete
```

The suite fails unless:

- stack and runner containers use the `none` log driver and have no JSON logs;
- API log/image directories are `tmpfs` and contain no log files;
- logging and search flags are disabled;
- no secondary search or vector database is running;
- MongoDB has no unexpected audit/analytics/history collection;
- `/mnt/secure-chat` is the active `secure_chat` dm-crypt mount;
- the canary deletion, collection compaction, zero-count check, and raw
  WiredTiger scan pass (with `--test-delete`); and
- `/var/log` is direct `tmpfs` with no disk-backed swap.

The destructive part affects only a unique UUID canary, but compaction briefly
locks each collection. Run it in a quiet period. Schedule weekly compaction:

```cron
0 3 * * 0 cd /path/to/secret-llm-chat && ./scripts/compact-db.sh >> /dev/null 2>&1
```

Replace the path only in the Pi's local crontab.

## Maintenance

The intentional `latest` LibreChat tag should be reviewed against upstream ARM64
release notes before merging:

```bash
docker compose pull
docker compose up -d --remove-orphans
./scripts/verify-zero-logs.sh
```

Do not copy the LUKS file to unencrypted storage or run privileged diagnostics
against its contents. Monitor free space, temperature, power, RAM, and filesystem
health without retaining chat content.

## Disaster recovery

Keep:

1. an offline copy of the LUKS passphrase and procedure;
2. an encrypted, integrity-checked copy of `/opt/secure-chat.luks` taken only
   while MongoDB is stopped and the mapping is closed; and
3. this repository plus newly provisioned local secrets.

Never put `.luks` data in Git, Actions artifacts, or unencrypted object storage.
To restore, reinstall 64-bit OS Lite and Docker, run host hardening, restore the
LUKS file with mode `0600`, provision a new `.env`, unlock, and run the full
verification. Losing the passphrase makes the database unrecoverable by design.
