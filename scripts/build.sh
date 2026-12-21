#!/usr/bin/env bash
# build.sh <version> <revision> <workdir>: fetches and verifies the upstream tarball and packages
# keycloak_<version>-1babyzzz<revision>_all.deb into <workdir>/out. No compilation (Keycloak is Java).
set -euo pipefail
v="$1"; rev="$2"; work="$3"
root="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$work/src" "$work/out"; work=$(cd "$work" && pwd)
"$root/scripts/fetch-verify.sh" "$v" "$work/src"
ver="$v-1babyzzz$rev"
d="$work/pkgroot"; rm -rf "$d"
mkdir -p "$d/DEBIAN" "$d/opt" "$d/usr/sbin" "$d/usr/lib/systemd/system" "$d/usr/share/doc/keycloak" "$d/etc/keycloak/extensions.d" "$d/var/lib/keycloak-extensions"
tar -xzf "$work/src/keycloak-$v.tar.gz" -C "$d/opt" --no-same-owner
mv "$d/opt/keycloak-$v" "$d/opt/keycloak"
K="$d/opt/keycloak"
[ -x "$K/bin/kc.sh" ] && [ -f "$K/version.txt" ] && [ -f "$K/conf/keycloak.conf" ] || { echo "unexpected tarball layout" >&2; exit 1; }
grep -q "$v" "$K/version.txt" || { echo "version.txt does not say $v" >&2; exit 1; }
# A host's conf/keycloak.conf (and cache-ispn.xml) belongs to the host: the stock files ship as *.dist only,
# so an upgrade can never replace them. providers/ and themes/ ship only the tarball's README.md; the host's own
# jars and themes are not owned by the package and stay.
mv "$K/conf/keycloak.conf" "$K/conf/keycloak.conf.dist"
[ -f "$K/conf/cache-ispn.xml" ] && mv "$K/conf/cache-ispn.xml" "$K/conf/cache-ispn.xml.dist"
mv "$K/LICENSE.txt" "$d/usr/share/doc/keycloak/copyright"
cat >> "$d/usr/share/doc/keycloak/copyright" <<'C'

---
This package repackages the official Keycloak release from https://github.com/keycloak/keycloak/releases without
changes to the code (https://github.com/baby-zzz/keycloak-deb). The tarball's sha1 and its detached signature
(Keycloak Bot key) were verified before packaging. Keycloak is released under the Apache License 2.0 (above).
Source: https://github.com/keycloak/keycloak
C
install -m 0644 "$root/packaging/keycloak.service" "$d/usr/lib/systemd/system/keycloak.service"
install -m 0755 "$root/packaging/keycloak-build" "$d/usr/sbin/keycloak-build"
install -m 0755 "$root/packaging/keycloak-extensions" "$d/usr/sbin/keycloak-extensions"
install -m 0644 "$root/packaging/README.Debian" "$d/usr/share/doc/keycloak/README.Debian"
for s in preinst postinst postrm; do install -m 0755 "$root/packaging/$s" "$d/DEBIAN/$s"; done
size=$(du -sk "$d/opt" "$d/usr" | awk '{s+=$1} END{print s}')
cat > "$d/DEBIAN/control" <<C
Package: keycloak
Version: $ver
Architecture: all
Maintainer: Baby Zzz's APT Repository <apt@babyzzz.app>
Installed-Size: $size
Section: web
Priority: optional
Depends: openjdk-21-jre-headless | java21-runtime-headless, adduser, curl
Suggests: postgresql
Homepage: https://www.keycloak.org/
Description: Keycloak $v identity and access management (official release)
 Official Keycloak release repackaged from the upstream tarball after its
 sha1 and signature were verified. Installs /opt/keycloak, the system user
 keycloak and a hardened keycloak.service. It never builds, starts or
 restarts Keycloak: every upgrade migrates the database one way, so a person
 does it, with a database dump first. See /usr/share/doc/keycloak/README.Debian.
 Optional add-ons (provider jars, themes) are installed only when the host
 opts in with /etc/keycloak/extensions.d/<name>.conf: keycloak-extensions.
C
find "$d" -type d -exec chmod 0755 {} +
dpkg-deb --root-owner-group -Zxz --build "$d" "$work/out/keycloak_${ver}_all.deb"
ls -l "$work/out"
