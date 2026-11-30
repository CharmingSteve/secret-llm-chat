#!/usr/bin/env bash
set -Eeuo pipefail

readonly container_file=/opt/secure-chat.luks
readonly key_file=/etc/secure-chat/key
readonly mapper=/dev/mapper/secure_chat
readonly mount_point=/mnt/secure-chat

[[ "$EUID" -eq 0 ]] || {
  echo "ERROR: Automatic unlock must run as root." >&2
  exit 1
}
[[ -f "$container_file" && -f "$key_file" && ! -L "$key_file" ]] || {
  echo "ERROR: The encrypted volume or automatic unlock key is missing." >&2
  exit 1
}
[[ "$(stat -c '%u:%a' "$key_file")" == "0:600" ]] || {
  echo "ERROR: The automatic unlock key must be owned by root with mode 0600." >&2
  exit 1
}

if ! mountpoint -q "$mount_point"; then
  if [[ ! -e "$mapper" ]]; then
    cryptsetup open --key-file "$key_file" "$container_file" secure_chat
  fi
  mkdir -p "$mount_point"
  mount -o noatime,nodev,nosuid "$mapper" "$mount_point"
fi

source_device="$(findmnt -n -o SOURCE --mountpoint "$mount_point")"
if [[ "$source_device" != "$mapper" ]] || [[ "$(lsblk -no TYPE "$source_device" | head -n 1)" != crypt ]]; then
  echo "ERROR: $mount_point is not backed by the secure_chat LUKS mapping." >&2
  exit 1
fi
[[ -d "$mount_point/mongodb" ]] || {
  echo "ERROR: The encrypted MongoDB directory is missing." >&2
  exit 1
}
