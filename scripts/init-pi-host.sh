#!/usr/bin/env bash
set -Eeuo pipefail

[[ "$EUID" -eq 0 ]] || {
  echo "ERROR: Run with sudo." >&2
  exit 1
}

apt-get update
apt-get install -y --no-install-recommends \
  cryptsetup \
  findutils \
  jq \
  python3-yaml \
  util-linux \
  ca-certificates
if apt-cache show zram-tools >/dev/null 2>&1; then
  apt-get install -y --no-install-recommends zram-tools
else
  apt-get install -y --no-install-recommends zram-config
fi

if command -v dphys-swapfile >/dev/null 2>&1; then
  dphys-swapfile swapoff || true
  dphys-swapfile uninstall || true
  systemctl disable --now dphys-swapfile.service 2>/dev/null || true
  systemctl mask dphys-swapfile.service 2>/dev/null || true
fi
swapoff -a

sysctl_file=/etc/sysctl.d/90-secret-llm-chat.conf
grep -qxF 'vm.swappiness=10' "$sysctl_file" 2>/dev/null ||
  printf 'vm.swappiness=10\n' >"$sysctl_file"
sysctl -p "$sysctl_file"

zram_defaults=/etc/default/zramswap
if [[ -e "$zram_defaults" ]]; then
  sed -i \
    -e 's/^[[:space:]]*PERCENT=.*/PERCENT=25/' \
    -e 's/^[[:space:]]*MAX_SIZE=.*/MAX_SIZE=1024/' \
    -e 's/^[[:space:]]*#\?[[:space:]]*ALGO=.*/ALGO=lz4/' \
    -e 's/^[[:space:]]*#\?[[:space:]]*#\?[[:space:]]*ALGORITHM=.*/ALGORITHM=lz4/' \
    "$zram_defaults"
  grep -q '^PERCENT=' "$zram_defaults" || printf 'PERCENT=25\n' >>"$zram_defaults"
  grep -q '^MAX_SIZE=' "$zram_defaults" || printf 'MAX_SIZE=1024\n' >>"$zram_defaults"
fi
systemctl enable --now zramswap.service 2>/dev/null ||
  systemctl enable --now zram-config.service 2>/dev/null ||
  true

mkdir -p /var/log /tmp
grep -Eq '^[^#].*[[:space:]]/var/log[[:space:]]+tmpfs[[:space:]]' /etc/fstab ||
  printf 'tmpfs /var/log tmpfs defaults,noatime,nosuid,nodev,noexec,mode=0755,size=64m 0 0\n' >>/etc/fstab
grep -Eq '^[^#].*[[:space:]]/tmp[[:space:]]+tmpfs[[:space:]]' /etc/fstab ||
  printf 'tmpfs /tmp tmpfs defaults,noatime,nosuid,nodev,mode=1777,size=128m 0 0\n' >>/etc/fstab
mountpoint -q /var/log || mount /var/log
mountpoint -q /tmp || mount /tmp

command -v docker >/dev/null 2>&1 || {
  echo "ERROR: Docker is not installed." >&2
  exit 1
}
docker compose version >/dev/null
docker info >/dev/null

if swapon --show=TYPE --noheadings | grep -Eq '^[[:space:]]*(file|partition)[[:space:]]*$'; then
  echo "ERROR: Disk-backed swap remains active." >&2
  exit 1
fi
[[ "$(findmnt -no FSTYPE -T /var/log)" == "tmpfs" ]] || {
  echo "ERROR: /var/log is not mounted on tmpfs." >&2
  exit 1
}
echo "Pi hardening is active: ZRAM, tmpfs logs/temp, no disk swap, and Docker available."
