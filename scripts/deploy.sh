#!/usr/bin/env bash
set -Eeuo pipefail

repo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"
export COMPOSE_FILE=docker-compose.yml:docker-compose.pi.yml

mount_source="$(findmnt -no SOURCE -T /mnt/secure-chat)"
mount_target="$(findmnt -no TARGET -T /mnt/secure-chat)"
if [[ "$mount_source" != /dev/mapper/secure_chat || "$mount_target" != /mnt/secure-chat ]] ||
  [[ "$(lsblk -no TYPE "$mount_source" | head -n 1)" != crypt ]]; then
  echo "ERROR: Unlock and mount the encrypted database before deployment." >&2
  exit 1
fi
[[ -d /mnt/secure-chat/mongodb && -f .env && -x /usr/bin/qemu-aarch64-static ]] || {
  echo "ERROR: Database directory, .env, or qemu-user-static is missing." >&2
  exit 1
}

interface="$(ip -4 route show default | awk '$1 == "default" { for (i = 1; i <= NF; i++) if ($i == "dev") { print $(i + 1); exit } }')"
[[ -n "$interface" ]] || {
  echo "ERROR: No default network interface was found." >&2
  exit 1
}
HOST_BIND_ADDRESS="$(ip -4 -o addr show dev "$interface" scope global | awk '{ split($4, address, "/"); print address[1]; exit }')"
export HOST_BIND_ADDRESS
python3 -c 'import ipaddress, os, sys
try:
    address = ipaddress.ip_address(os.environ["HOST_BIND_ADDRESS"])
    networks = [ipaddress.ip_network(network) for network in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")]
    sys.exit(0 if any(address in network for network in networks) else 1)
except ValueError:
    sys.exit(1)' || {
  echo "ERROR: The default interface does not have a private IPv4 address." >&2
  exit 1
}

docker compose config --quiet
docker compose config --format json | python3 -c 'import json, sys
config = json.load(sys.stdin)
mounts = config["services"]["mongodb"]["volumes"]
if not any(mount.get("type") == "bind" and mount.get("source") == "/mnt/secure-chat/mongodb" and mount.get("target") == "/data/db" for mount in mounts):
    sys.exit("ERROR: MongoDB must use the encrypted database directory.")'
./scripts/pull-local-model.sh
docker compose pull --quiet
docker compose up -d --wait --wait-timeout 300 --pull never
docker compose up -d --wait --wait-timeout 300 --pull never --force-recreate api
