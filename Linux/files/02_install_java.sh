#!/bin/bash
set -euo pipefail

WORK=/tmp/airsonic-build
REPO="${AIRSONIC_REPO:-airsonic/airsonic}"
GH_API="https://api.github.com/repos/${REPO}/releases?per_page=100"
mkdir -p "$WORK"

curl -fsSL --retry 5 -H "Accept: application/vnd.github+json" "$GH_API" -o "$WORK/releases.json"
AIRSONIC_TAG="$(jq -r '
  [ .[] | select(.draft == false and .prerelease == false)
        | select(.tag_name | test("^v?[0-9]+\\.[0-9]+\\.[0-9]+$")) ]
  | sort_by(.tag_name | sub("^v"; "") | split(".") | map(tonumber))
  | last | .tag_name' "$WORK/releases.json")"
if [ -z "$AIRSONIC_TAG" ] || [ "$AIRSONIC_TAG" = "null" ]; then
  echo "Stable Airsonic release not found in $REPO"
  exit 1
fi
AIRSONIC_VERSION="${AIRSONIC_TAG#v}"
echo "Latest stable Airsonic ($REPO): $AIRSONIC_VERSION"

ASSET='.[] | select(.tag_name == $t) | .assets[] | select(.name == "airsonic.war")'
WAR_URL="$(jq -r --arg t "$AIRSONIC_TAG" "first($ASSET) | .browser_download_url" "$WORK/releases.json")"
WAR_SHA="$(jq -r --arg t "$AIRSONIC_TAG" "first($ASSET) | .digest // empty" "$WORK/releases.json")"
WAR_SHA="${WAR_SHA#sha256:}"
if [ -z "$WAR_URL" ] || [ "$WAR_URL" = "null" ]; then
  echo "airsonic.war not found in release $AIRSONIC_TAG"
  exit 1
fi
if [ -z "$WAR_SHA" ]; then
  SUMS_URL="$(jq -r --arg t "$AIRSONIC_TAG" 'first(.[] | select(.tag_name == $t) | .assets[] | select(.name | test("checksums.*\\.sha(256)?$"))) | .browser_download_url' "$WORK/releases.json")"
  if [ -n "$SUMS_URL" ] && [ "$SUMS_URL" != "null" ]; then
    WAR_SHA="$(curl -fsSL --retry 5 "$SUMS_URL" | awk '$2 ~ /airsonic\.war$/ { print $1; exit }')"
  fi
fi
echo "Downloading $WAR_URL"
curl -fsSL --retry 5 "$WAR_URL" -o "$WORK/airsonic.war"
if [ -n "$WAR_SHA" ]; then
  echo "$WAR_SHA  $WORK/airsonic.war" | sha256sum -c -
else
  echo "WARNING: SHA256 for airsonic.war is not published, checksum skipped"
fi

rm -rf "$WORK/war"
mkdir -p "$WORK/war"
unzip -q "$WORK/airsonic.war" -d "$WORK/war"
grep -E '^(Implementation-Version|Build-Jdk-Spec|Spring-Boot-Version):' "$WORK/war/META-INF/MANIFEST.MF" || true

APP_CLASS="$WORK/war/WEB-INF/classes/org/airsonic/player/Application.class"
[ -f "$APP_CLASS" ] || { echo "Application.class not found in war"; exit 1; }
read -r B1 B2 < <(od -An -j6 -N2 -tu1 "$APP_CLASS")
CLASS_MAJOR=$(( B1 * 256 + B2 ))
JAVA_MAJOR=$(( CLASS_MAJOR - 44 ))
echo "Application.class: class file major $CLASS_MAJOR -> requires Java $JAVA_MAJOR"
if [ "$JAVA_MAJOR" -lt 8 ] || [ "$JAVA_MAJOR" -gt 40 ]; then
  echo "Unexpected Java version: $JAVA_MAJOR"
  exit 1
fi

ADOPTIUM_URL="https://api.adoptium.net/v3/assets/latest/${JAVA_MAJOR}/hotspot?architecture=x64&image_type=jdk&os=linux&vendor=eclipse"
curl -fsSL --retry 5 "$ADOPTIUM_URL" -o "$WORK/jdk.json"
JDK_RELEASE="$(jq -r '.[0].release_name' "$WORK/jdk.json")"
JDK_LINK="$(jq -r '.[0].binary.package.link' "$WORK/jdk.json")"
JDK_SHA256="$(jq -r '.[0].binary.package.checksum' "$WORK/jdk.json")"
if [ -z "$JDK_LINK" ] || [ "$JDK_LINK" = "null" ]; then
  echo "Temurin JDK $JAVA_MAJOR for Linux x64 not found"
  exit 1
fi
echo "Temurin release: $JDK_RELEASE"

curl -fsSL --retry 5 "$JDK_LINK" -o "$WORK/jdk.tar.gz"
echo "$JDK_SHA256  $WORK/jdk.tar.gz" | sha256sum -c -

JAVA_DIR="/opt/java/temurin-${JAVA_MAJOR}"
rm -rf "$JAVA_DIR"
mkdir -p "$JAVA_DIR"
tar -xzf "$WORK/jdk.tar.gz" -C "$JAVA_DIR" --strip-components=1
ln -sfn "$JAVA_DIR" /opt/java/current
ln -sf /opt/java/current/bin/java /usr/local/bin/java
cat > /etc/profile.d/java.sh <<'PROFILE'
export JAVA_HOME=/opt/java/current
export PATH="$JAVA_HOME/bin:$PATH"
PROFILE
/opt/java/current/bin/java -version

cat > "$WORK/build.env" <<ENV
AIRSONIC_VERSION=$AIRSONIC_VERSION
JAVA_MAJOR=$JAVA_MAJOR
JDK_RELEASE=$JDK_RELEASE
ENV
