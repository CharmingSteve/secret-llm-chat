# Private LibreChat on ARM64 Linux

An ARM64 LibreChat deployment for Raspberry Pi with Bedrock and a local Ollama
model. MongoDB data is stored in a LUKS2 volume; the OS, boot partition, and
`.env` are not encrypted. Containers discard logs.

> **Public repository warning:** Never commit `.env`, cloud credentials, private
> keys, WireGuard keys, passwords, account identifiers, or
> deployment-specific values. Enable GitHub Secret Scanning and Push Protection,
> protect `main`, and install the local hook in every clone.

## Raspberry Pi Compose command

The Pi's ignored `.env` sets:

```dotenv
COMPOSE_FILE=docker-compose.yml:docker-compose.pi.yml
```

Therefore, run ordinary Compose commands from the Pi checkout:

```bash
docker compose config
docker compose pull
docker compose up -d
```

Compose merges [docker-compose.yml](./docker-compose.yml) with
[docker-compose.pi.yml](./docker-compose.pi.yml). The Pi override does not
repeat the API image; it inherits the pinned image from the base file and adds
the Pi-specific MongoDB emulation, networking, and Ollama service. To make the
file selection explicit instead of relying on `.env`, use:

```bash
docker compose -f docker-compose.yml -f docker-compose.pi.yml up -d
```

`librechat.example.yaml` is a separate reference copy of the upstream
LibreChat example. It is not mounted or used by this deployment.

## Architecture

```text
Client devices
      |
WireGuard VPN (recommended)
      |
      v
+------------ Raspberry Pi -----------------------------------------+
| LibreChat (LAN:3080) <-------> MongoDB (CPU emulated on Pi 4)      |
|        |                           |                              |
|        +------> Ollama             |                              |
|                         /mnt/secure-chat/mongodb                  |
|                                    |                              |
|                       LUKS2 /opt/secure-chat.luks                 |
+-------------------------------------------------------------------+
      |
      | outbound Bedrock inference
      v
Amazon Bedrock
```

The deployment script binds port 3080 to the default interface's private IPv4
address. The Pi Compose override defaults to `0.0.0.0:3080`, so a direct
`docker compose up -d` after configuration remains reachable on the trusted LAN.
Set `HOST_BIND_ADDRESS` to the Pi's private IPv4 address for the narrower bind.
HTTP does not encrypt passwords or chat traffic: use it only on a trusted LAN, or
configure HTTPS through a reverse proxy.
Ollama is reachable only from the internal Docker network; it has no published
host port.

## 1. Protect the public repository

On GitHub:

1. Enable **Settings > Code security > Secret scanning** and **Push protection**.
2. Protect `main` and require pull requests and the Secret scanning workflow.
3. Restrict Actions permissions and workflow dispatch to administrators.

In every clone:

```bash
./scripts/install-git-hooks.sh
```

The hook rejects staged `.env` files, credential state, AWS access keys, and private
key blocks. The included gitleaks workflow scans pushes and pull requests.
Never force-add ignored files. A committed secret must be revoked and rotated;
deleting it from a later commit does not erase it from Git history or old CI logs.

## 2. Flash and harden Raspberry Pi OS

Install 64-bit Raspberry Pi OS, Docker Engine, and Compose v2. On Raspberry Pi 4,
install the CPU emulator and YAML parser:

```bash
sudo apt-get install -y qemu-user-static python3-yaml
```

MongoDB 5 and later do not officially support the Pi 4's ARMv8.0 CPU. This
deployment runs MongoDB 7 with QEMU CPU emulation; it is slower and is not a
MongoDB-supported production configuration.

`scripts/init-pi-host.sh` optionally changes system-wide swap and logging. Review
its effects before running it: Docker's `none` log driver alone does not make
the host's logs or swap nonpersistent.

## 3. Create the Bedrock IAM user and role

Run AWS administration on a trusted workstation, not on the Pi:

```bash
aws sts get-caller-identity
BEDROCK_AWS_DEFAULT_REGION=YOUR_AWS_REGION ./infra/setup-bedrock-iam.sh
```

The script creates `librechat-bedrock-svc` and `librechat-pi-bedrock`. The user
can assume only that role. The role has only `bedrock:InvokeModel` and
`bedrock:InvokeModelWithResponseStream` permissions, restricted to the exact
regional model ARNs, global inference-profile ARNs, and profile destination
model ARNs in `infra/iam-policy-bedrock.json`. The role has no IAM, Marketplace,
model-discovery, logging, or guardrail permissions.
The script does not create an access key. Create one separately and transfer its
values securely to the Pi's ignored `.env`; AWS cannot reveal the secret again.

Confirm that **Model Invocation Logging is OFF** in the configured region:

```bash
aws bedrock get-model-invocation-logging-configuration --region YOUR_AWS_REGION
```

An empty result means no Bedrock invocation log destination is configured.
This setting is account-wide and can be changed by an administrator; CloudTrail
and other AWS logging are separate. To remove the service user, its keys, and
the role:

```bash
./infra/cleanup-bedrock-iam.sh
```

### Model access and presets

The configured models are checked in `us-east-1`. Global inference profiles are
preferred whenever available; regional foundation models are used only when
Bedrock does not publish a global profile. The requested model mapping and IAM
routing are:

| Model | Bedrock model or profile ID | IAM resource type |
| --- | --- | --- |
| Claude Sonnet 5.5 | `global.anthropic.claude-sonnet-5-5` | Global profile plus destination model ARNs |
| Amazon Nova Pro | `amazon.nova-pro-v1:0` | Regional foundation model ARN |
| GLM 4.7 | `zai.glm-4.7` | Regional foundation model ARN |
| Claude Haiku 5.5 | `global.anthropic.claude-haiku-5-5` | Global profile plus destination model ARNs |
| GPT-OSS 120B | `openai.gpt-oss-120b-1:0` | Regional foundation model ARN |
| GPT-6 Luna | `global.openai.gpt-6-luna` | Global profile plus destination model ARNs |
| MiniMax M2.5 | `minimax.minimax-m2.5` | Regional foundation model ARN |
| Kimi K3.1 | `global.moonshotai.kimi-k3.1` | Global profile plus destination model ARNs |

The IAM template uses `${BEDROCK_AWS_DEFAULT_REGION}` and
`${BEDROCK_AWS_ACCOUNT_ID}` placeholders, both replaced by
`infra/setup-bedrock-iam.sh`. Global profiles must authorize both the
account-scoped profile ARN and the exact destination model ARNs returned by
`aws bedrock get-inference-profile`. Regional models authorize only the
foundation model ARN in the configured region. Mistral Large 3, Nova Lite
(summarization), DeepSeek V3.2, Qwen3 Next 80B, and Gemma 3 27B remain restricted
to their configured regional model ARNs.

Verify availability for your region before changing the list:

```bash
aws bedrock list-foundation-models --region YOUR_AWS_REGION --output table
aws bedrock list-inference-profiles --region YOUR_AWS_REGION --output table
aws bedrock get-foundation-model-availability --region YOUR_AWS_REGION \
  --model-id mistral.mistral-large-3-675b-instruct
```

The YAML omits `guardrailConfig`; this does not remove provider safeguards,
account-level policies, or restrictions inherent to a model. Model access and
responses vary by provider. First use of a third-party model can initiate a
Marketplace subscription and accept its terms, and inference incurs charges.
Review pricing and the provider license first. If activation is required, use an
authorized administrator in the Bedrock console, not the runtime service user.
AWS Marketplace permissions are not granted to the service user.
The checked-in policy does not grant guardrail administration or invocation
logging permissions, but does not explicitly deny them: another attached policy
could grant them. The discovery APIs require wildcard resource permissions, which
the restricted policy does not grant. Use the operator profile for discovery.
Cross-region inference profiles also require permissions for their destination
model ARNs; check those destinations and update the policy before using them.

When changing the model catalog, preserve the existing `librechat.yaml`
structure. Keep `interface.modelSelect`, `interface.parameters`, and
`interface.presets` enabled; do not add `modelSpecs`; and update model IDs only
inside `endpoints.bedrock.models` and the existing `endpoints.custom` model
lists. The ordinary endpoint lists are required to expose both Bedrock and the
local Ollama/Qwen models in the selector. After every model-list edit, verify
that both `huihui_ai/qwen3-abliterated:1.7b` and
`huihui_ai/qwen3.5-abliterated:2b` remain under the `Ollama Qwen` endpoint.

To save a creative-writing preset, select a model in LibreChat, open its
parameters, and enter a neutral system prompt such as "Help me write fictional
stories in a clear, matter-of-fact style." Save it as a preset and select it for
new chats. Availability of default-preset controls depends on the LibreChat
version. Existing conversations may retain their original model.

## 4. Create the MongoDB-only LUKS2 volume

Run once:

```bash
sudo ./scripts/setup-luks-volume.sh
```

When prompted to confirm formatting, type `YES` in uppercase. Typing `yes`
aborts the operation. If setup is aborted, the script may leave an empty
`/opt/secure-chat.luks` file; it will refuse to overwrite that file on a retry.
Verify the file contains no data before removing it—never delete an existing
encrypted volume to make the script run.

This creates a sparse 4 GB `/opt/secure-chat.luks`, formats it as LUKS2 and ext4,
opens it as `secure_chat`, and mounts it at `/mnt/secure-chat` with `noatime`.
Store the passphrase only in an offline recovery process. Never place it in this
repository, `.env`, a script, or GitHub Secrets.

Give the MongoDB container's unprivileged user access to the mounted directory:

```bash
sudo chown 999:999 /mnt/secure-chat/mongodb
```

The database directory is bind-mounted into the container, so recreating a
container or rebooting does not delete its data. The Pi Compose configuration
uses `restart: unless-stopped`; configure the Docker startup guard below before
deploying it, so Docker cannot start while the encrypted volume is locked.

### Enable unattended unlock on the Pi

This stores an additional LUKS key on the same Pi as the encrypted volume.
Someone who obtains its storage can obtain the key, so this weakens protection
against theft. Keep the existing passphrase as a separate recovery method.
Docker will fail to start, including for unrelated containers, if unlocking or
mount verification fails.

On the Pi, from the deployment directory, create and enroll a new root-only
key. The `luksAddKey` command prompts for the existing LUKS passphrase:

```bash
sudo install -d -m 0700 /etc/secure-chat
sudo sh -c 'umask 077; set -C; head -c 64 /dev/urandom > /etc/secure-chat/key'
sudo cryptsetup luksAddKey /opt/secure-chat.luks /etc/secure-chat/key
sudo cryptsetup open --test-passphrase --key-file /etc/secure-chat/key /opt/secure-chat.luks
```

Do not overwrite or delete an existing key on a retry. If enrollment fails,
resolve the error before continuing. Install the root-owned Docker startup guard:

```bash
sudo install -m 0755 scripts/auto-unlock-chat.sh /usr/local/sbin/secure-chat-auto-unlock
sudo install -d -m 0755 /etc/systemd/system/docker.service.d
sudo install -m 0644 systemd/docker-secure-chat.conf /etc/systemd/system/docker.service.d/secure-chat.conf
sudo systemctl daemon-reload
sudo /usr/local/sbin/secure-chat-auto-unlock
```

The guard runs before the Docker daemon starts and refuses to start it unless
the expected encrypted mount and database directory are available. Install it
before enabling the restart policies. A manually stopped container remains
stopped until started manually. Locking the volume is temporary: the next
Docker startup unlocks it again.

For manual unlock and deployment:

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
Set the Bedrock region, `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, and
`BEDROCK_AWS_PROFILE=bedrock`; leave the `BEDROCK_AWS_ACCESS_KEY_ID` and
`BEDROCK_AWS_SECRET_ACCESS_KEY` variables unset so the role profile is used.
Set `BEDROCK_AWS_CONFIG_FILE=./.bedrock-aws-config` and create that ignored file
with mode `0600`:

```ini
[profile bedrock]
role_arn = YOUR_BEDROCK_ROLE_ARN
credential_source = Environment
region = YOUR_AWS_REGION
```

The `.env.example` Pi default includes
`COMPOSE_FILE=docker-compose.yml:docker-compose.pi.yml`, so ordinary
`docker compose` commands use the Pi-specific configuration. Existing Pi
deployments must add it once if their `.env` predates this setting.
Keep `HOST_BIND_ADDRESS=0.0.0.0` for LAN-wide reachability, or replace it with the
Pi's private IPv4 address before deployment for a narrower bind.
Set `DOMAIN_CLIENT` and `DOMAIN_SERVER` to your chosen origin. Passkeys require
HTTPS outside localhost; set `ALLOW_PASSKEY_LOGIN=false` when using LAN HTTP.

The configured Bedrock models must be enabled in the Bedrock account and
included in the IAM role policy by `infra/setup-bedrock-iam.sh`. The runtime
model allowlist is stored in `.env`; newly copied environments already include
the full list. Existing deployments must update `BEDROCK_AWS_MODELS` from
`.env.example` without copying secret values.

Start and inspect the stack:

```bash
./scripts/unlock-chat.sh
docker compose ps
```

The Node heap is limited to 1.5 GB, and MongoDB uses a 0.5 GB WiredTiger cache.
Docker memory limits require kernel memory cgroup support; verify that support
on the host. Create a user with registration disabled:

```bash
docker compose exec -i api npm run create-user
```

The CLI displays the password while typing. When asked whether the email is
verified, choose `Y` to avoid requiring an email server. Keep
`ALLOW_REGISTRATION=false`; `ALLOW_UNVERIFIED_EMAIL_LOGIN=true` also permits
unverified accounts without an email service.

`SESSION_EXPIRY=2592000000` and `REFRESH_TOKEN_EXPIRY=2592000000` keep both the
browser's access token and its persistent refresh cookie valid for up to 30 days.
LibreChat refreshes short-lived access tokens, but setting only the refresh
expiry leaves the default 15-minute access-token lifetime and can sign users out
when a refresh attempt fails while they are typing. After changing these values,
sign in again to create cookies and tokens with the new expiry. Use a trusted
device and HTTPS or a VPN: a stolen session can otherwise remain usable until it
expires or is revoked.

### Local model

Open LibreChat at `http://<pi-hostname>:3080`, sign in, and start a new chat.
Choose an endpoint and model in the model selector:

| Endpoint | Model | Approximate size | Short Pi 4 test |
| --- | --- | --- | --- |
| Ollama / Local Llama 3.2 3B | `huihui_ai/llama3.2-abliterate:3b` | 2.2 GB | 0.8–1.2 tokens/sec |
| Ollama Qwen / Local Qwen | `huihui_ai/qwen3-abliterated:1.7b` | 1.1 GB | 1.2–1.5 tokens/sec |
| Ollama Qwen / Local Qwen | `huihui_ai/qwen3.5-abliterated:2b` | 1.9 GB | about 1.2 tokens/sec |
| XPS vLLM / XPS GPU | discovered from `http://192.168.88.218:8000/v1/models` | varies | faster, GPU-backed |
| XPS vLLM CPU / XPS CPU | discovered from `http://192.168.88.218:8001/v1/models` | varies | full-weight CPU-backed |

The XPS entries are separate endpoints and do not modify the Bedrock or
Raspberry Pi Ollama model lists. The active model displayed under each endpoint
is discovered from that XPS vLLM port. The CPU endpoint is configured for both
the 4B default (`/models/inference/qwen3-4b-abliterated-v2`) and the retained 8B
model (`/models/inference/qwen3-8b-heretic`); whichever model vLLM currently
serves is selected from LibreChat without changing the other endpoint groups.

These are short tests on an 8 GB Pi 4, not comprehensive quality benchmarks;
speed varies with prompt length and system load. The models are experimental
third-party modifications, not a guarantee of response quality. Thinking is
disabled for both Qwen models; Llama has no separate thinking mode.

Models run on the Pi's CPU with a default 2,048-token context. Only one model is
kept loaded and one generation runs at a time; switching models requires loading
the new one. Existing chats may retain their original model, so start a new
chat when changing models.

The deployment script downloads the models and verifies their pinned manifests
on first use. The temporary downloader has internet access only while retrieving
model files; the running Ollama service uses an internal Docker network and cloud
features are disabled. Model files are stored under `data/ollama` on the host
and bind-mounted into Ollama at `/models`, so they survive container recreation.
The host filesystem is unencrypted; chat history remains in encrypted MongoDB.
Ollama loads weights into RAM for inference. Host swap is not encrypted by this
project and could contain memory from running processes.

## 6. Verify zero logs and test deletion

Run:

```bash
./scripts/verify-zero-logs.sh
./scripts/verify-zero-logs.sh --test-delete
```

The suite fails unless:

- stack containers use the `none` log driver and have no JSON logs;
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

### Troubleshooting login failures

If the login page rejects an existing local account, first check MongoDB rather
than changing the password, creating another user, or regenerating the JWT and
credential secrets. LibreChat can still answer `/health` while its authentication
backend is unavailable because that endpoint does not guarantee that MongoDB is
reachable.

An observed Pi failure mode is that Docker reports the MongoDB container as
`running (unhealthy)` while its recorded container PID no longer exists. The
health check cannot execute (`cannot exec in a stopped state`), and LibreChat
cannot read the user record. `restart: unless-stopped` does not recover this
state because Docker still considers the container to be running.

Check the encrypted storage before restarting anything:

```bash
sudo cryptsetup status secure_chat
findmnt -no SOURCE,TARGET,FSTYPE,OPTIONS -T /mnt/secure-chat
df -h /mnt/secure-chat
```

The mount source must be `/dev/mapper/secure_chat`, and the target must be
`/mnt/secure-chat`. If the mapping or mount is missing, recover it with
`./scripts/unlock-chat.sh`; do not recreate the LUKS volume or database
directory.

Then distinguish a container-state failure from a storage failure:

```bash
mongodb_id="$(docker compose ps -q mongodb)"
test -n "$mongodb_id"
docker inspect --format 'status={{.State.Status}} health={{if .State.Health}}{{.State.Health.Status}}{{end}} pid={{.State.Pid}}' "$mongodb_id"
pid="$(docker inspect --format '{{.State.Pid}}' "$mongodb_id")"
test -d "/proc/$pid"
docker exec "$mongodb_id" mongosh --quiet \
  --eval 'db.adminCommand({ping:1}).ok' admin
```

If `/proc/$pid` is absent, or `docker exec` reports a stopped state while Docker
reports the container as running, restart only the MongoDB container:

```bash
docker compose restart mongodb
```

MongoDB runs under QEMU on the Pi, so startup can take longer than on x86.
Re-run the `docker exec ... ping` check until it returns `1`, then confirm the
container becomes healthy:

```bash
docker compose ps mongodb
```

Do not remove the container, recreate the Compose project with `-v`, format the
LUKS volume, delete `/mnt/secure-chat/mongodb`, or change `JWT_SECRET` as part
of this recovery. Those actions do not repair a stale process state and can
destroy credentials, chats, or existing sessions. After MongoDB reports
healthy, sign in again with the existing account. If MongoDB is healthy and the
database still cannot answer the ping, investigate the encrypted mount and
WiredTiger files without enabling chat logs or copying database contents off
the secured volume.

The intentional `latest` LibreChat tag should be reviewed against upstream ARM64
release notes before merging:

```bash
./scripts/deploy.sh
./scripts/verify-zero-logs.sh
```

The deployment script recreates only the `api` container after the stack is
healthy. This is required because `librechat.yaml` is bind-mounted as a single
file and replacing it on the host leaves an existing container attached to the
old file inode until the API container is recreated. MongoDB and Ollama are not
recreated by this step.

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

## License

This project is licensed under the
[GNU Affero General Public License v3](./LICENSE).
