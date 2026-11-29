#!/usr/bin/env bash
set -Eeuo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly repo_root
readonly container_file=/opt/secure-chat.luks
readonly mapper=/dev/mapper/secure_chat
readonly mount_point=/mnt/secure-chat

[[ -f "$container_file" ]] || {
  echo "ERROR: $container_file does not exist. Run scripts/setup-luks-volume.sh once first." >&2
  exit 1
}
if [[ ! -e "$mapper" ]]; then
  sudo cryptsetup open "$container_file" secure_chat
fi
if ! mountpoint -q "$mount_point"; then
  sudo mkdir -p "$mount_point"
  sudo mount -o noatime,nodev,nosuid "$mapper" "$mount_point"
fi
sudo install -d -m 0700 "$mount_point/mongodb"

source_device="$(findmnt -no SOURCE -T "$mount_point")"
if [[ "$source_device" != "$mapper" ]] || [[ "$(lsblk -no TYPE "$source_device" | head -n 1)" != "crypt" ]]; then
  echo "ERROR: $mount_point is not backed by the secure_chat LUKS mapping." >&2
  exit 1
fi

cd "$repo_root"
[[ -f .env ]] || {
  echo "ERROR: Create the local .env from .env.example before starting LibreChat." >&2
  exit 1
}
docker compose up -d
