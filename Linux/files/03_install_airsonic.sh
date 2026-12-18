#!/bin/bash
set -euo pipefail

WORK=/tmp/airsonic-build
. "$WORK/build.env"

if ! id airsonic >/dev/null 2>&1; then
  useradd --system --user-group --home-dir /var/airsonic --shell /sbin/nologin airsonic
fi
install -d -o root     -g root     -m 0755 /opt/airsonic
install -d -o airsonic -g airsonic -m 0750 /var/airsonic
install -d -o airsonic -g airsonic -m 0755 /var/music /var/music/Podcast /var/playlists
install -o root -g root -m 0644 "$WORK/airsonic.war" /opt/airsonic/airsonic.war

cat > /opt/airsonic/VERSION <<VER
AIRSONIC_VERSION=$AIRSONIC_VERSION
JAVA_VERSION=$JDK_RELEASE
VER

cat > /etc/systemd/system/airsonic.service <<'UNIT'
[Unit]
Description=Airsonic media server
After=network-online.target
Wants=network-online.target

[Service]
User=airsonic
Group=airsonic
WorkingDirectory=/var/airsonic
ExecStart=/opt/java/current/bin/java -Xmx512m -Djava.awt.headless=true \
  -Dairsonic.home=/var/airsonic \
  -Dairsonic.defaultMusicFolder=/var/music \
  -Dairsonic.defaultPodcastFolder=/var/music/Podcast \
  -Dairsonic.defaultPlaylistFolder=/var/playlists \
  -Dserver.port=4040 \
  -jar /opt/airsonic/airsonic.war
# Java коректно завершується по SIGTERM (код 143)
SuccessExitStatus=143
Restart=on-failure
RestartSec=10
TimeoutStartSec=300

[Install]
WantedBy=multi-user.target
UNIT

systemctl daemon-reload
systemctl enable airsonic.service
systemctl is-enabled airsonic.service

if command -v firewall-cmd >/dev/null && systemctl is-active --quiet firewalld; then
  firewall-cmd --permanent --add-port=4040/tcp
  firewall-cmd --reload
fi
if command -v ufw >/dev/null && [[ "$(ufw status)" == *"Status: active"* ]]; then
  ufw allow 4040/tcp
fi
ls -la /opt/airsonic /var/airsonic
