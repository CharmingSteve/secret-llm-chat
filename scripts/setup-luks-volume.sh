#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

[[ "$EUID" -eq 0 ]] || {
  echo "ERROR: Run with sudo." >&2
  exit 1
}

readonly container_file=/opt/secure-chat.luks
readonly mapper_name=secure_chat
readonly mount_point=/mnt/secure-chat

if [[ -e "$container_file" ]] || [[ -e "/dev/mapper/$mapper_name" ]] || mountpoint -q "$mount_point"; then
  echo "ERROR: Secure-chat storage already exists or is mounted; refusing to overwrite it." >&2
  exit 1
fi

apt-get update
apt-get install -y --no-install-recommends cryptsetup e2fsprogs
truncate -s 4G "$container_file"
chmod 600 "$container_file"
echo "Choose a strong, unique LUKS passphrase and keep it outside this repository."
cryptsetup luksFormat --type luks2 "$container_file"
cryptsetup open "$container_file" "$mapper_name"
mkfs.ext4 -m 1 "/dev/mapper/$mapper_name"
mkdir -p "$mount_point"
mount -o noatime,nodev,nosuid "/dev/mapper/$mapper_name" "$mount_point"
install -d -m 0700 "$mount_point/mongodb"
printf 'Encrypted database volume is mounted at %s.\n' "$mount_point"
