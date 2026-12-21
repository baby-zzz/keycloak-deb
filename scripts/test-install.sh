#!/usr/bin/env bash
# test-install.sh <expected-version> : run as root in a clean Ubuntu container. /debs holds the new keycloak_*_all.deb,
# /prev (optional) the previous package version's .deb; without one, the new deb is installed over itself.
set -euo pipefail
exp="$1"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
new=$(ls /debs/keycloak_*_all.deb)
prev=$(ls /prev/keycloak_*_all.deb 2>/dev/null | head -1 || true)
[ -n "$prev" ] || { echo "no previous package: the upgrade test reinstalls the new package"; prev=$new; }
echo "new:  $new"; echo "prev: $prev"
dpkg-deb -f "$new" Architecture | grep -qx all
apt-get install -y -qq adduser >/dev/null

# 1. refuses to install over a directory no package owns
mkdir -p /opt/keycloak/bin; touch /opt/keycloak/bin/kc.sh
if dpkg -i --force-depends "$new" >/dev/null 2>&1; then echo "install over an unowned /opt/keycloak was not refused" >&2; exit 1; fi
echo "ok: refuses an unowned /opt/keycloak"; rm -rf /opt/keycloak

# 2. install (dependencies pulled by apt), nothing is started or built
apt-get install -y -qq "$prev"
dpkg -s keycloak | grep -E '^(Package|Version|Architecture|Depends):'
getent passwd keycloak && getent group keycloak
[ "$(stat -c '%U:%G %a' /opt/keycloak/data)" = "keycloak:keycloak 750" ]
[ "$(stat -c '%U' /opt/keycloak)" = keycloak ] && [ "$(stat -c '%U' /opt/keycloak/bin/kc.sh)" = keycloak ]
[ -f /usr/lib/systemd/system/keycloak.service ]
grep -q 'ReadWritePaths=/opt/keycloak/data' /usr/lib/systemd/system/keycloak.service
grep -q 'ExecStart=/opt/keycloak/bin/kc.sh start --optimized' /usr/lib/systemd/system/keycloak.service
! grep -q -i -E 'babyzzz|fischer|JAVA_HOME=/' /usr/lib/systemd/system/keycloak.service
[ -e /opt/keycloak/needs-build ] && grep -q "ExecStartPre=/usr/bin/test ! -e /opt/keycloak/needs-build" /usr/lib/systemd/system/keycloak.service
[ ! -e /opt/keycloak/conf/keycloak.conf ] && [ -f /opt/keycloak/conf/keycloak.conf.dist ]
echo "ok: user, data dir, ownership, unit, conf.dist"

# 3. a host's configuration, a provider jar and a theme; build with it
cat > /opt/keycloak/conf/keycloak.conf <<'C'
db=dev-file
http-enabled=true
hostname-strict=false
# host-marker-123
C
# a valid (empty) zip, so that kc.sh build accepts it as a provider jar
printf 'PK\005\006\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0' > /opt/keycloak/providers/host-provider.jar
jar_sum=$(sha256sum /opt/keycloak/providers/host-provider.jar)
mkdir -p /opt/keycloak/themes/hosttheme/login && echo parent=keycloak > /opt/keycloak/themes/hosttheme/login/theme.properties
chown -R keycloak:keycloak /opt/keycloak
keycloak-build >/tmp/build1.log 2>&1 || { tail -30 /tmp/build1.log; exit 1; }
[ ! -e /opt/keycloak/needs-build ] && [ -f /opt/keycloak/lib/quarkus/quarkus-application.dat ]
echo "ok: keycloak-build (kc.sh build) on the first install clears the marker"

# 4. upgrade: the host's files stay, the old build goes, a new build works
conf_sum=$(sha256sum /opt/keycloak/conf/keycloak.conf)
apt-get install -y -qq --reinstall "$new" 2>&1 | tail -5   # apt, so that the new dependency (curl) is pulled in
[ "$(dpkg-query -W -f '${Version}' keycloak)" = "$(dpkg-deb -f "$new" Version)" ]
[ "$(sha256sum /opt/keycloak/conf/keycloak.conf)" = "$conf_sum" ] && grep -q host-marker-123 /opt/keycloak/conf/keycloak.conf
[ "$(sha256sum /opt/keycloak/providers/host-provider.jar)" = "$jar_sum" ]
[ -f /opt/keycloak/themes/hosttheme/login/theme.properties ]
[ -e /opt/keycloak/needs-build ]
[ "$(stat -c '%U' /opt/keycloak/providers/host-provider.jar)" = keycloak ]
echo "ok: upgrade keeps conf/keycloak.conf, providers/, themes/; the marker blocks the unit until the next build"

# 5. version, build after the upgrade, nothing running
echo "version.txt: $(cat /opt/keycloak/version.txt)"; grep -q "$exp" /opt/keycloak/version.txt
keycloak-build >/tmp/build2.log 2>&1 || { tail -30 /tmp/build2.log; exit 1; }
[ ! -e /opt/keycloak/needs-build ]
v=$(runuser -u keycloak -- /opt/keycloak/bin/kc.sh --version 2>&1 | tail -3); echo "$v"; echo "$v" | grep -q "$exp"
! pgrep -f quarkus >/dev/null

# 6. opt-in add-ons (keycloak-extensions): own script
bash "$(dirname "$0")/test-extensions.sh" "$exp"
echo KEYCLOAK TESTS PASSED
