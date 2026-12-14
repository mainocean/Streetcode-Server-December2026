#!/bin/bash
# HC-35: mount the EFS file system that keeps uploads and the TLS
# certificate across instance replacements. TLS in transit, IAM auth
# (the file system policy allows only the EB instance role).
set -euo pipefail

EFS_ID=$(/opt/elasticbeanstalk/bin/get-config environment -k EFS_ID)
MNT=/mnt/efs

if ! rpm -q amazon-efs-utils >/dev/null 2>&1; then
  dnf install -y -q amazon-efs-utils
fi

mkdir -p "$MNT"
if ! mountpoint -q "$MNT"; then
  for i in $(seq 1 12); do
    mount -t efs -o tls,iam,_netdev "$EFS_ID":/ "$MNT" && break
    echo "EFS not reachable yet ($i/12), retrying" >&2
    sleep 10
  done
fi
mountpoint -q "$MNT"

# API container runs as 10001 (Dockerfile); certbot state stays root-only
install -d -o 10001 -g 10001 -m 0750 "$MNT/blobs"
install -d -o root -g root -m 0700 "$MNT/letsencrypt"
