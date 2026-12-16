#!/bin/bash
# HC-35: EB writes every environment property and secret into one .env.
# Give each container only its own: STREETCODE_*/ASPNETCORE_* to the API,
# OAUTH2_PROXY_* to oauth2-proxy. Host settings (EFS_ID, AWS_REGION, ...)
# stay with the hooks. Empty values are dropped.
set -euo pipefail
cd /var/app/staging

umask 077
grep -E '^(STREETCODE_|ASPNETCORE_)[A-Za-z0-9_]*=.+' .env > api.env || true
grep -E '^OAUTH2_PROXY_[A-Z0-9_]*=.+' .env > oauth2-proxy.env || true

for f in api.env oauth2-proxy.env; do
  [[ -s "$f" ]] || { echo "$f is empty: check the EB environment properties" >&2; exit 1; }
done
