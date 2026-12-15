#!/bin/bash
# HC-35: Let's Encrypt certificate for <EB elastic ip>.sslip.io.
#
# The account and certificates live on EFS, so a new instance every morning
# reuses them and only renews when fewer than 30 days are left (Let's
# Encrypt allows 5 duplicate certificates a week). HTTP-01 runs standalone
# on port 80 before nginx starts. If it fails, nginx gets a self-signed
# certificate so the site still comes up, and the deploy log says why.
set -euo pipefail

CERTBOT_IMAGE=docker.io/certbot/certbot:v5.11.0
LE_DIR=/mnt/efs/letsencrypt
OUT=/opt/streetcode/tls
NGINX_UID=101   # nginx user in nginxinc/nginx-unprivileged

REGION=$(/opt/elasticbeanstalk/bin/get-config environment -k AWS_REGION)
EMAIL=$(/opt/elasticbeanstalk/bin/get-config environment -k ACME_EMAIL)

imds() {
  local token
  token=$(curl -sf -X PUT http://169.254.169.254/latest/api/token \
    -H 'X-aws-ec2-metadata-token-ttl-seconds: 60')
  curl -sf -H "X-aws-ec2-metadata-token: $token" "http://169.254.169.254/latest/meta-data/$1"
}

# EB attaches its Elastic IP during bootstrap: wait for it, so the name is
# not taken from a throwaway address
IID=$(imds instance-id)
IP=""
for i in $(seq 1 24); do
  IP=$(aws ec2 describe-addresses --region "$REGION" \
        --filters "Name=instance-id,Values=$IID" \
        --query 'Addresses[0].PublicIp' --output text 2>/dev/null || true)
  [[ "$IP" =~ ^[0-9.]+$ ]] && break
  echo "Elastic IP not attached yet ($i/24)" >&2
  sleep 5
done
[[ "$IP" =~ ^[0-9.]+$ ]] || { echo "no Elastic IP on $IID" >&2; exit 1; }
HOST="${IP//./-}.sslip.io"
echo "Site name: $HOST"

needs_cert() {
  local crt="$LE_DIR/live/$HOST/fullchain.pem"
  [[ -s "$crt" ]] || return 0
  ! openssl x509 -checkend $((30 * 24 * 3600)) -noout -in "$crt"
}

if needs_cert; then
  # Whatever runs now holds port 80 (our nginx on a redeploy, the EB sample
  # app on the first one): stop it for the challenge, compose starts ours
  docker ps -q --filter publish=80 | xargs -r docker stop
  if docker run --rm -p 80:80 -v "$LE_DIR:/etc/letsencrypt" "$CERTBOT_IMAGE" \
       certonly --standalone --non-interactive --agree-tos \
       --email "$EMAIL" --no-eff-email --keep-until-expiring \
       --key-type ecdsa -d "$HOST"; then
    echo "Certificate for $HOST is in place"
  else
    echo "WARNING: Let's Encrypt failed for $HOST, serving a self-signed certificate" >&2
  fi
fi

install -d -o root -g "$NGINX_UID" -m 0750 "$OUT"
if [[ -s "$LE_DIR/live/$HOST/fullchain.pem" ]]; then
  install -o root -g "$NGINX_UID" -m 0640 "$LE_DIR/live/$HOST/fullchain.pem" "$OUT/fullchain.pem"
  install -o root -g "$NGINX_UID" -m 0640 "$LE_DIR/live/$HOST/privkey.pem" "$OUT/privkey.pem"
else
  openssl req -x509 -nodes -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
    -days 7 -subj "/CN=$HOST" -addext "subjectAltName=DNS:$HOST" \
    -keyout "$OUT/privkey.pem" -out "$OUT/fullchain.pem"
  chown root:"$NGINX_UID" "$OUT"/*.pem
  chmod 0640 "$OUT"/*.pem
fi
