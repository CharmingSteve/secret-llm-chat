#!/usr/bin/env bash
set -Eeuo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly repo_root
readonly mount_point=/mnt/secure-chat

cd "$repo_root"
docker compose down
if mountpoint -q "$mount_point"; then
  sudo umount "$mount_point"
fi
if [[ -e /dev/mapper/secure_chat ]]; then
  sudo cryptsetup close secure_chat
fi
echo "LibreChat is stopped and the encrypted chat volume is locked."
