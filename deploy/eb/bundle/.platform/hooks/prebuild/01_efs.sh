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

mount_efs() {
  for i in $(seq 1 12); do
    mount -t efs -o tls,iam,_netdev "$EFS_ID":/ "$MNT" && return 0
    echo "EFS not reachable yet ($i/12), retrying" >&2
    sleep 10
  done
  return 1
}

mkdir -p "$MNT"
mountpoint -q "$MNT" || mount_efs
mountpoint -q "$MNT"

# IAM rights are checked when EFS is mounted. A mount left from an earlier
# deployment keeps the old rights (e.g. root squashed before the file system
# policy allowed ClientRootAccess): mount again if root cannot write.
probe="$MNT/.eb-root-write-check"
if ! { touch "$probe" && rm -f "$probe"; } 2>/dev/null; then
  echo "EFS mounted without root write access, mounting again" >&2
  umount "$MNT"
  mount_efs
  touch "$probe" && rm -f "$probe"
fi

# API container runs as 10001 (Dockerfile); certbot state stays root-only
install -d -o 10001 -g 10001 -m 0750 "$MNT/blobs"
install -d -o root -g root -m 0700 "$MNT/letsencrypt"
