#!/usr/bin/env bash
#
# create-nfs-share.sh - Install an NFS server on Ubuntu and export a directory.
#
# Tested target: Ubuntu 20.04 / 22.04 / 24.04
#
# Usage:
#   sudo ./create-nfs-share.sh -p <path> -c <client(s)> [-o <options>] [-u <uid>] [-g <gid>] [-m <mode>]
#
#   -p  Absolute path to share (created if missing)          (required)
#   -c  Allowed client(s), comma-separated: CIDR, IP or '*'  (required)
#   -o  Export options   (default: rw,sync,no_subtree_check,root_squash)
#   -u  Owner UID        (default: 65534 / nobody)
#   -g  Owner GID        (default: 65534 / nogroup)
#   -m  Directory mode   (default: 0775)
#
# Examples:
#   # Share for Kubernetes (nfs-subdir-external-provisioner / csi-driver-nfs)
#   sudo ./create-nfs-share.sh -p /srv/nfs/k8s -c 192.168.10.0/24 -o "rw,sync,no_subtree_check,no_root_squash"
#
#   # Read-only share for two clients
#   sudo ./create-nfs-share.sh -p /srv/nfs/iso -c "10.0.0.5,10.0.0.6" -o "ro,sync,no_subtree_check"

set -euo pipefail

SHARE_PATH=""
CLIENTS=""
OPTIONS="rw,sync,no_subtree_check,root_squash"
OWNER_UID="65534"
OWNER_GID="65534"
MODE="0775"

log()  { echo -e "\e[32m[INFO]\e[0m  $*"; }
warn() { echo -e "\e[33m[WARN]\e[0m  $*"; }
die()  { echo -e "\e[31m[ERROR]\e[0m $*" >&2; exit 1; }
usage() { sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }

while getopts ":p:c:o:u:g:m:h" opt; do
  case "$opt" in
    p) SHARE_PATH="$OPTARG" ;;
    c) CLIENTS="$OPTARG" ;;
    o) OPTIONS="$OPTARG" ;;
    u) OWNER_UID="$OPTARG" ;;
    g) OWNER_GID="$OPTARG" ;;
    m) MODE="$OPTARG" ;;
    h|*) usage ;;
  esac
done

# ---------- pre-checks ----------
[[ $EUID -eq 0 ]]        || die "Run as root (sudo)."
[[ -n "$SHARE_PATH" ]]   || die "Share path (-p) is required."
[[ -n "$CLIENTS" ]]      || die "Allowed client(s) (-c) is required."
[[ "$SHARE_PATH" = /* ]] || die "Share path must be absolute."

. /etc/os-release
[[ "$ID" == "ubuntu" ]] || die "This script supports Ubuntu only (detected: $ID)."

IFS=',' read -r -a CLIENT_LIST <<< "$CLIENTS"

# ---------- install NFS server ----------
if ! dpkg -s nfs-kernel-server &>/dev/null; then
  log "Installing nfs-kernel-server..."
  apt-get update -y
  DEBIAN_FRONTEND=noninteractive apt-get install -y nfs-kernel-server
else
  log "nfs-kernel-server already installed."
fi

# ---------- create directory ----------
if [[ ! -d "$SHARE_PATH" ]]; then
  log "Creating $SHARE_PATH"
  mkdir -p "$SHARE_PATH"
else
  warn "$SHARE_PATH already exists; keeping its contents."
fi
chown "${OWNER_UID}:${OWNER_GID}" "$SHARE_PATH"
chmod "$MODE" "$SHARE_PATH"
log "Owner ${OWNER_UID}:${OWNER_GID}, mode ${MODE}"

# ---------- update /etc/exports (idempotent) ----------
EXPORTS_FILE="/etc/exports"
touch "$EXPORTS_FILE"
cp -a "$EXPORTS_FILE" "${EXPORTS_FILE}.bak.$(date +%Y%m%d%H%M%S)"

EXPORT_LINE="$SHARE_PATH"
for c in "${CLIENT_LIST[@]}"; do
  EXPORT_LINE+=" ${c}(${OPTIONS})"
done

# Drop any existing entry for this exact path, then add the new one
TMP=$(mktemp)
awk -v p="$SHARE_PATH" '$1 != p' "$EXPORTS_FILE" > "$TMP"
echo "$EXPORT_LINE" >> "$TMP"
cat "$TMP" > "$EXPORTS_FILE"
rm -f "$TMP"
log "Export entry: $EXPORT_LINE"

# ---------- start service & apply ----------
systemctl enable --now nfs-kernel-server
exportfs -ra
log "nfs-kernel-server is $(systemctl is-active nfs-kernel-server)"

# ---------- firewall (ufw) ----------
if command -v ufw &>/dev/null && ufw status | grep -q "Status: active"; then
  log "Opening NFS (2049/tcp) in ufw"
  for c in "${CLIENT_LIST[@]}"; do
    if [[ "$c" == "*" ]]; then
      ufw allow 2049/tcp >/dev/null
    else
      ufw allow from "$c" to any port 2049 proto tcp >/dev/null
    fi
  done
else
  warn "ufw not active; ensure TCP 2049 is reachable from clients."
fi

# ---------- verify ----------
log "Current exports:"
exportfs -v

SERVER_IP=$(hostname -I | awk '{print $1}')
cat <<EOF

NFS share is ready.

On an Ubuntu client:
  sudo apt-get install -y nfs-common
  sudo mkdir -p /mnt/nfs
  sudo mount -t nfs ${SERVER_IP}:${SHARE_PATH} /mnt/nfs

Persist in /etc/fstab:
  ${SERVER_IP}:${SHARE_PATH}  /mnt/nfs  nfs  defaults,_netdev  0  0

Kubernetes PersistentVolume snippet:
  nfs:
    server: ${SERVER_IP}
    path: ${SHARE_PATH}
EOF
