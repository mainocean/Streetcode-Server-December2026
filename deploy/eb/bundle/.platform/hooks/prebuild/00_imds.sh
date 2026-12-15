#!/bin/bash
# HC-35: containers must not reach the instance metadata service. The EB
# instance role reads the stack's secrets; with IMDS reachable, any code in
# the API or nginx container could take its credentials. AL2023 allows two
# hops, and EB has no option for the hop limit, so drop container traffic
# to IMDS in DOCKER-USER (the host itself is not affected).
set -euo pipefail

for addr in 169.254.169.254 fd00:ec2::254; do
  case "$addr" in *:*) ipt=ip6tables ;; *) ipt=iptables ;; esac
  command -v "$ipt" >/dev/null || continue
  "$ipt" -nL DOCKER-USER >/dev/null 2>&1 || continue
  "$ipt" -C DOCKER-USER -d "$addr" -j DROP 2>/dev/null \
    || "$ipt" -I DOCKER-USER -d "$addr" -j DROP
done
iptables -C DOCKER-USER -d 169.254.169.254 -j DROP
