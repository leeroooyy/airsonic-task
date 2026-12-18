#!/bin/bash
set -euo pipefail

WORK=/tmp/airsonic-build
TEST_HOME="$WORK/home"
. "$WORK/build.env"

hex() { printf '%s' "$1" | od -An -tx1 | tr -d ' \n'; }
rest_status() {
  curl -s -m 10 "http://127.0.0.1:4040/rest/$1.view?u=admin&p=enc:$(hex "$2")&v=1.15.0&c=packer&f=json${3:-}" \
    | jq -r '."subsonic-response".status // empty' 2>/dev/null || true
}

/opt/java/current/bin/java -version
systemctl is-enabled airsonic.service

rm -rf "$TEST_HOME"
install -d -o airsonic -g airsonic -m 0750 "$TEST_HOME"
runuser -u airsonic -- /opt/java/current/bin/java -Xmx512m -Djava.awt.headless=true \
  -Dairsonic.home="$TEST_HOME" -Dserver.port=4040 \
  -jar /opt/airsonic/airsonic.war >"$WORK/verify.out" 2>&1 &
AIRSONIC_PID=$!

READY=no
for i in $(seq 1 60); do
  sleep 5
  if [ "$(rest_status ping admin)" = "ok" ]; then READY=yes; break; fi
  kill -0 "$AIRSONIC_PID" 2>/dev/null || { echo "Airsonic process exited"; break; }
  echo "Waiting for Airsonic... ($i/60)"
done
if [ "$READY" != yes ]; then
  grep -E 'ERROR|Exception|Caused' "$WORK/verify.out" | head -n 20 || true
  tail -n 30 "$WORK/verify.out"
  echo "Airsonic did not start"
  exit 1
fi
echo "REST ping with default admin/admin: ok"

[ -n "$(ss -Hltn 'sport = :4040')" ]
HTTP_CODE="$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:4040/login)"
echo "GET /login: HTTP $HTTP_CODE"
[ "$HTTP_CODE" = "200" ]

set +x
TEST_PASS="$(tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 16 || true)"
[ "$(rest_status changePassword admin "&username=admin&password=enc:$(hex "$TEST_PASS")")" = "ok" ]
[ "$(rest_status ping "$TEST_PASS")" = "ok" ]
[ "$(rest_status ping admin)" = "failed" ]
echo "REST changePassword: ok (new password works, admin/admin rejected)"
set -x

kill -TERM "$AIRSONIC_PID" 2>/dev/null || true
pkill -TERM -u airsonic -f airsonic.war || true
for _ in $(seq 1 60); do
  pgrep -u airsonic -f airsonic.war >/dev/null || break
  sleep 1
done
pkill -KILL -u airsonic -f airsonic.war || true
rm -rf "$TEST_HOME"
[ -z "$(ls -A /var/airsonic)" ]

echo "BUILD_SUMMARY airsonic=$AIRSONIC_VERSION java=$JDK_RELEASE"
