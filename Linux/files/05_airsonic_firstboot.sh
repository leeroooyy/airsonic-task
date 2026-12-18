#!/bin/bash
set -euo pipefail

CREDS_DIR=/root/Airsonic_creds
CREDS="$CREDS_DIR/credentials.txt"
if [ -f "$CREDS" ]; then
  exit 0
fi
install -d -m 0700 "$CREDS_DIR"

hex() { printf '%s' "$1" | od -An -tx1 | tr -d ' \n'; }
rest_status() {
  curl -s -m 10 "http://127.0.0.1:4040/rest/$1.view?u=admin&p=enc:$(hex "$2")&v=1.15.0&c=firstboot&f=json${3:-}" \
    | jq -r '."subsonic-response".status // empty' 2>/dev/null || true
}

systemctl enable --now airsonic

READY=no
for _ in $(seq 1 60); do
  if [ "$(rest_status ping admin)" = "ok" ]; then READY=yes; break; fi
  sleep 5
done
if [ "$READY" != yes ]; then
  journalctl -u airsonic -n 50 --no-pager || true
  echo "Airsonic REST API is not available with default credentials"
  exit 1
fi

set +x
LEN=$(( 12 + RANDOM % 6 ))
ADMIN_PASS="$(tr -dc 'A-Za-z0-9' < /dev/urandom | head -c "$LEN" || true)"
if [ "$(rest_status changePassword admin "&username=admin&password=enc:$(hex "$ADMIN_PASS")")" != "ok" ] \
   || [ "$(rest_status ping "$ADMIN_PASS")" != "ok" ]; then
  echo "Failed to change Airsonic admin password"
  exit 1
fi
echo "Airsonic admin password changed (${#ADMIN_PASS} chars)"

IMDS_TOKEN="$(curl -sf -m 5 -X PUT http://169.254.169.254/latest/api/token -H 'X-aws-ec2-metadata-token-ttl-seconds: 60' || true)"
PUBLIC_IP="$(curl -sf -m 5 -H "X-aws-ec2-metadata-token: $IMDS_TOKEN" http://169.254.169.254/latest/meta-data/public-ipv4 || true)"
[[ "$PUBLIC_IP" =~ ^[0-9]+(\.[0-9]+){3}$ ]] || PUBLIC_IP=""

umask 077
{
  echo "# Airsonic - credentials of this VM (generated on first start)"
  echo "AIRSONIC_URL=http://${PUBLIC_IP:-<public-ip>}:4040/"
  echo "ADMIN_USER=admin"
  echo "ADMIN_PASSWORD=${ADMIN_PASS}"
  echo "MUSIC_FOLDER=/var/music"
  cat /opt/airsonic/VERSION
} > "$CREDS"
chmod 600 "$CREDS"
ls -la "$CREDS_DIR"
