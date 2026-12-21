#!/usr/bin/env bash
# test-extensions.sh <expected-version> : tests the opt-in add-on mechanism (keycloak-extensions). Runs as root in the
# same clean Ubuntu container as test-install.sh, after it, with the new keycloak package installed and built.
set -euo pipefail
exp="$1"
export DEBIAN_FRONTEND=noninteractive
K=/opt/keycloak
CONF=/etc/keycloak/extensions.d
STATE=/var/lib/keycloak-extensions
T=/tmp/ext-test
rm -rf "$T"; mkdir -p "$T"
apt-get install -y -qq python3 openssl >/dev/null

fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok: $*"; }
sum() { sha256sum "$1" | cut -d' ' -f1; }
tree_sum() { find "$K/providers" "$K/themes" -type f -print0 | sort -z | xargs -0 sha256sum | sha256sum | cut -d' ' -f1; }
refuses() { # description, command...: must fail, and change nothing
  local d=$1; shift
  local before; before=$(tree_sum)
  if "$@" >"$T/out.log" 2>&1; then cat "$T/out.log"; fail "$d: was not refused"; fi
  [ "$(tree_sum)" = "$before" ] || fail "$d: files changed"
  ok "$d: refused, nothing changed"
}
writeconf() { # name url sha built_for [credentials]
  { echo "# test"; echo "name=$1"; echo "url=$2"; echo "sha256=$3"; echo "built_for=$4"; [ -z "${5:-}" ] || echo "credentials=$5"; } > "$CONF/$1.conf"
  chmod 0644 "$CONF/$1.conf"
}

# an add-on tarball: a provider jar (a valid jar with a manifest and one resource, no class), a theme with one file
mkaddon() { # name tag built-for jarname -> $T/<name>-<tag>.tar.gz
  local name=$1 tag=$2 bf=$3 jar=$4 d="$T/tree-$1-$2"
  rm -rf "$d"; mkdir -p "$d/providers" "$d/themes/$name-theme/login"
  python3 -I - "$d/providers/$jar" "$tag" <<'PY'
import sys, zipfile
z = zipfile.ZipFile(sys.argv[1], "w")
z.writestr("META-INF/MANIFEST.MF", "Manifest-Version: 1.0\n")
z.writestr("addon.txt", sys.argv[2] + "\n")
z.close()
PY
  echo "parent=keycloak" > "$d/themes/$name-theme/login/theme.properties"
  echo "$tag" > "$d/themes/$name-theme/login/marker-$tag.txt"
  { echo "name=$name"; echo "built-for=$bf"; echo "commit=test$tag"; (cd "$d" && find providers themes -type f | sort | xargs sha256sum); } > "$d/MANIFEST"
  tar --owner=0 --group=0 -czf "$T/$name-$tag.tar.gz" -C "$d" MANIFEST providers themes
}
# a hostile tarball: a valid add-on plus one bad entry
mkevil() { # kind -> $T/evil-<kind>.tar.gz
  python3 -I - "$1" "$T/evil-$1.tar.gz" "$exp" <<'PY'
import io, sys, tarfile, hashlib
kind, out, ver = sys.argv[1:4]
jar = b"PK\x05\x06" + b"\0" * 18
man = "name=evil\nbuilt-for=%s\ncommit=x\n%s  providers/ok.jar\n" % (ver, hashlib.sha256(jar).hexdigest())
t = tarfile.open(out, "w:gz")
def add(name, data=b"", typ=tarfile.REGTYPE, link=""):
    i = tarfile.TarInfo(name); i.size = len(data) if typ == tarfile.REGTYPE else 0; i.type = typ; i.linkname = link; i.mode = 0o644
    t.addfile(i, io.BytesIO(data) if typ == tarfile.REGTYPE else None)
add("MANIFEST", man.encode()); add("providers/ok.jar", jar)
if kind == "traversal": add("providers/../../evil.jar", b"x")
elif kind == "absolute": add("/opt/keycloak/evil.jar", b"x")
elif kind == "symlink": add("themes/t/link", typ=tarfile.SYMTYPE, link="/etc/passwd")
elif kind == "hardlink": add("themes/t/link", typ=tarfile.LNKTYPE, link="providers/ok.jar")
elif kind == "device": add("themes/t/dev", typ=tarfile.CHRTYPE)
elif kind == "toplevel": add("conf/keycloak.conf", b"x")
t.close()
PY
}

KEYCLOAK_VERSION=$(head -n1 "$K/version.txt" | awk '{print $NF}')
[ "$KEYCLOAK_VERSION" = "$exp" ] || fail "version.txt says $KEYCLOAK_VERSION, expected $exp"

# ---- 0. opt-in: the directory exists and is empty after install, status and sync do nothing without a conf
[ -d "$CONF" ] && [ -z "$(ls -A "$CONF")" ] || fail "$CONF is not an empty directory"
[ -x /usr/sbin/keycloak-extensions ] || fail "keycloak-extensions is not installed"
keycloak-extensions status | grep -q "^keycloak $exp" || fail "status without confs"
keycloak-extensions sync > "$T/none.log"; grep -q "nothing to do" "$T/none.log" || fail "sync without confs"
if runuser -u keycloak -- /usr/sbin/keycloak-extensions status >/dev/null 2>&1; then fail "a non-root user could run status"; fi
ok "no conf, no add-on; root only"
base_sum=$(tree_sum)

# ---- 1. dry run, then sync from a file:// URL
mkaddon testext v1 "$exp" testext-1.jar
sha1=$(sum "$T/testext-v1.tar.gz")
writeconf testext "file://$T/testext-v1.tar.gz" "$sha1" "$exp"
keycloak-extensions sync --dry-run | tee "$T/dry.log"
grep -q "plan: install add-on testext" "$T/dry.log" && grep -q "providers/testext-1.jar" "$T/dry.log" || fail "dry run printed no plan"
[ "$(tree_sum)" = "$base_sum" ] && [ ! -e "$STATE/testext.list" ] || fail "dry run changed something"
keycloak-extensions status | grep -q "^testext .*files=not-installed" || fail "status before sync"
ok "--dry-run prints the plan and changes nothing"

# the build marker is set, as after an upgrade; sync's keycloak-build must clear it
: > "$K/needs-build"
keycloak-extensions sync | tee "$T/sync1.log"
grep -q "keycloak-build: built" "$T/sync1.log" || fail "sync did not run keycloak-build"
[ ! -e "$K/needs-build" ] || fail "needs-build still set after sync"
[ "$(stat -c '%U:%G %a' "$K/providers/testext-1.jar")" = "keycloak:keycloak 644" ] || fail "jar ownership"
[ "$(stat -c '%U:%G' "$K/themes/testext-theme/login/theme.properties")" = "keycloak:keycloak" ] || fail "theme ownership"
[ -f "$K/themes/testext-theme/login/marker-v1.txt" ] && [ -f "$STATE/testext.list" ] || fail "files or list missing"
[ -f "$K/providers/host-provider.jar" ] && [ -f "$K/themes/hosttheme/login/theme.properties" ] || fail "the host's own files went away"
[ -f "/var/cache/keycloak-extensions/$sha1.tar.gz" ] || fail "download not cached"
runuser -u keycloak -- /opt/keycloak/bin/kc.sh --version >/dev/null 2>&1 || fail "kc.sh does not run after sync"
st=$(keycloak-extensions status); echo "$st"
echo "$st" | grep -q "^testext sha256=$sha1 built_for=$exp commit=testv1 files=ok(" || fail "status after sync"
ok "sync from file:// installs, builds once, clears the marker; status ok"

keycloak-extensions sync | tee "$T/sync1b.log"
grep -q "up to date" "$T/sync1b.log" && ! grep -q "keycloak-build: built" "$T/sync1b.log" || fail "a second sync was not a no-op"
ok "a second sync does nothing"

# ---- 2. status notices a modified file; sync repairs it
echo tamper >> "$K/providers/testext-1.jar"
if keycloak-extensions status > "$T/st.log"; then fail "status exit code for a modified file"; fi
grep -q "files=mismatch(modified=1" "$T/st.log" || fail "status did not show the modification"
keycloak-extensions sync >/dev/null
keycloak-extensions status | grep -q "files=ok" || fail "sync did not repair"
ok "status shows a modified file, sync repairs it"

# ---- 3. refusals: nothing changes
bad=$(printf '%064d' 0)
writeconf testext "file://$T/testext-v1.tar.gz" "$bad" "$exp"
refuses "a wrong sha256" keycloak-extensions sync
grep -q "sha256 mismatch" "$T/out.log" || fail "no sha256 message"
[ -z "$(ls /var/cache/keycloak-extensions/.dl.* 2>/dev/null)" ] || fail "a partial download stayed in the cache"
writeconf testext "file://$T/testext-v1.tar.gz" "$sha1" "0.0.1"
refuses "a wrong built_for" keycloak-extensions sync
grep -q "built_for=0.0.1" "$T/out.log" || fail "no built_for message"
mkaddon testext bf 0.0.1 testext-bf.jar      # its MANIFEST says built-for 0.0.1, the conf says the installed version
writeconf testext "file://$T/testext-bf.tar.gz" "$(sum "$T/testext-bf.tar.gz")" "$exp"
refuses "a MANIFEST built-for that differs" keycloak-extensions sync
rm -f "$CONF/testext.conf"
mkdir -p "$T/ren"; cp "$T/testext-v1.tar.gz" "$T/ren/x.tar.gz"           # its MANIFEST name is testext
writeconf other "file://$T/ren/x.tar.gz" "$sha1" "$exp"
refuses "a MANIFEST name that differs from the conf name" keycloak-extensions sync
grep -q "differs from the conf name" "$T/out.log" || fail "no name message"
rm -f "$CONF/other.conf"
for kind in traversal absolute symlink hardlink device toplevel; do
  mkevil $kind
  writeconf evil "file://$T/evil-$kind.tar.gz" "$(sum "$T/evil-$kind.tar.gz")" "$exp"
  refuses "a $kind entry" keycloak-extensions sync
  [ ! -e "$K/evil.jar" ] && [ ! -e /opt/evil.jar ] && [ ! -e "$K/providers/../../evil.jar" ] || fail "$kind: a file escaped"
done
rm -f "$CONF/evil.conf"
# a file that does not match the MANIFEST
mkaddon testext tamper "$exp" testext-t.jar
d="$T/tree-testext-tamper"; echo changed >> "$d/themes/testext-theme/login/marker-tamper.txt"
tar --owner=0 --group=0 -czf "$T/tamper.tar.gz" -C "$d" MANIFEST providers themes
writeconf evil "file://$T/tamper.tar.gz" "$(sum "$T/tamper.tar.gz")" "$exp"
refuses "a file that differs from the MANIFEST" keycloak-extensions sync
rm -f "$CONF/evil.conf"
# configuration the package refuses: a plain http URL, a relative file URL, user info, a conf writable by others, a wrong name
for u in "http://127.0.0.1/x.tar.gz" "file://relative/x.tar.gz" "ftp://127.0.0.1/x" "https://user:pw@127.0.0.1/x.tar.gz" "file:///tmp/../etc/x"; do
  writeconf bad "$u" "$sha1" "$exp"
  refuses "the url $u" keycloak-extensions sync
done
writeconf bad "file://$T/ren/x.tar.gz" "$sha1" "$exp"; chmod 0666 "$CONF/bad.conf"
refuses "a conf writable by others" keycloak-extensions sync
writeconf bad "file://$T/ren/x.tar.gz" "$sha1" "$exp"; sed -i 's/^name=bad/name=other/' "$CONF/bad.conf"
refuses "a conf whose name differs from its file name" keycloak-extensions sync
rm -f "$CONF/bad.conf"
refuses "--restart without systemd" keycloak-extensions sync --restart
writeconf testext "file://$T/testext-v1.tar.gz" "$sha1" "$exp"
keycloak-extensions status | grep -q "^testext .*files=ok" || fail "state damaged by the refusals"

# ---- 4. a second version replaces the first
mkaddon testext v2 "$exp" testext-2.jar
sha2=$(sum "$T/testext-v2.tar.gz")
writeconf testext "file://$T/testext-v2.tar.gz" "$sha2" "$exp"
keycloak-extensions status | grep -q "pending=conf-sha256-differs" || fail "status does not show the pending update"
keycloak-extensions sync | tee "$T/sync2.log"
grep -q "keycloak-build: built" "$T/sync2.log" || fail "no build after the update"
[ ! -e "$K/providers/testext-1.jar" ] && [ ! -e "$K/themes/testext-theme/login/marker-v1.txt" ] || fail "the previous version's files stayed"
[ -f "$K/providers/testext-2.jar" ] && [ -f "$K/themes/testext-theme/login/marker-v2.txt" ] || fail "the new version is not installed"
[ -f "$K/providers/host-provider.jar" ] || fail "the host's jar went away"
[ ! -e "/var/cache/keycloak-extensions/$sha1.tar.gz" ] || fail "the old download stayed in the cache"
keycloak-extensions status | grep -q "sha256=$sha2 built_for=$exp commit=testv2 files=ok" || fail "status after the update"
! grep -q "testext-1.jar" "$STATE/testext.list" && grep -q "testext-2.jar" "$STATE/testext.list" || fail "list not updated"
ok "a second version: old files removed, new files installed"

# ---- 5. a file another add-on owns is never overwritten
mkaddon second v1 "$exp" testext-2.jar       # wants providers/testext-2.jar, owned by testext
writeconf second "file://$T/second-v1.tar.gz" "$(sum "$T/second-v1.tar.gz")" "$exp"
refuses "a file another add-on owns" keycloak-extensions sync
grep -q "belongs to the add-on '" "$T/out.log" || fail "no ownership message"
rm -f "$CONF/second.conf"
ok "refuses to overwrite another add-on's file"

# ---- 6. https with a header from a credentials file (a local https server, a self-signed certificate)
mkdir -p "$T/srv"; cp "$T/testext-v1.tar.gz" "$T/srv/v1.tar.gz"
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$T/srv.key" -out "$T/srv.crt" -days 2 -subj /CN=127.0.0.1 \
  -addext "subjectAltName=IP:127.0.0.1" >/dev/null 2>&1
cat > "$T/srv.py" <<'PY'
import http.server, ssl, sys, time
port, crt, key, root, token = sys.argv[1:6]
class H(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *a, **k): super().__init__(*a, directory=root, **k)
    def do_GET(self):
        if self.headers.get("Authorization") != "Bearer " + token: self.send_error(401); return
        if "slow=1" in self.path: time.sleep(4)
        super().do_GET()
    def log_message(self, *a): pass
s = http.server.ThreadingHTTPServer(("127.0.0.1", int(port)), H)
c = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); c.load_cert_chain(crt, key); s.socket = c.wrap_socket(s.socket, server_side=True)
s.serve_forever()
PY
TOKEN=s3cr3t-token-$RANDOM$RANDOM
python3 -I "$T/srv.py" 8443 "$T/srv.crt" "$T/srv.key" "$T/srv" "$TOKEN" & SRV=$!
trap 'kill $SRV 2>/dev/null || true' EXIT
for _ in $(seq 20); do (echo > /dev/tcp/127.0.0.1/8443) 2>/dev/null && break; sleep 0.5; done
export CURL_CA_BUNDLE="$T/srv.crt"
echo "Authorization: Bearer $TOKEN" > "$T/cred"; chmod 0600 "$T/cred"
echo "Authorization: Bearer wrong" > "$T/cred-wrong"; chmod 0600 "$T/cred-wrong"
writeconf testext "https://127.0.0.1:8443/v1.tar.gz?slow=1&sig=querysecret" "$sha1" "$exp" "$T/cred"
refuses "https with the wrong credentials header" bash -c "sed -i 's#^credentials=.*#credentials=$T/cred-wrong#' $CONF/testext.conf; keycloak-extensions sync"
sed -i "s#^credentials=.*#credentials=$T/cred#" "$CONF/testext.conf"
refuses "https with a credentials file readable by others" bash -c "chmod 0644 $T/cred; keycloak-extensions sync"
chmod 0600 "$T/cred"
# while curl runs, neither the token nor the signed query is on a command line; curl gets -H @file
(keycloak-extensions sync > "$T/https.log" 2>&1; echo $? > "$T/https.rc") &
seen=0
for _ in $(seq 30); do
  for p in /proc/[0-9]*; do
    c=$(tr '\0' ' ' < "$p/cmdline" 2>/dev/null || true)
    case $c in curl*127.0.0.1:8443*) seen=1; case $c in *"$TOKEN"*) fail "the token is on curl's command line";; esac
      case $c in *"-H @$T/cred"*) ;; *) fail "curl was not given -H @file: $c";; esac
      case $c in *"--proto =https,file"*) ;; *) fail "curl without --proto =https,file";; esac
      case $c in *"--fail"*) ;; *) fail "curl without --fail";; esac;; esac
  done
  [ $seen = 1 ] && break; sleep 0.2
done
[ $seen = 1 ] || fail "never saw the curl process"
for _ in $(seq 120); do [ -f "$T/https.rc" ] && break; sleep 1; done
cat "$T/https.log"; [ "$(cat "$T/https.rc")" = 0 ] || fail "the https sync failed"
grep -q "$TOKEN\|querysecret" "$T/https.log" && fail "a secret in the log"
journalctl -q 2>/dev/null | grep -q "$TOKEN\|querysecret" && fail "a secret in the journal"
[ -f "$K/providers/testext-1.jar" ] && [ ! -e "$K/providers/testext-2.jar" ] || fail "https install (back to v1)"
ok "https: the header file goes to curl as -H @file (--proto =https,file --fail), never on a command line or in the log"
kill $SRV 2>/dev/null || true; trap - EXIT
unset CURL_CA_BUNDLE

# ---- 7. an apt upgrade or reinstall leaves add-ons, the conf and the state alone, and sets the marker
before=$(tree_sum); conf_sum=$(sum "$CONF/testext.conf"); list_sum=$(sum "$STATE/testext.list")
new=$(ls /debs/keycloak_*_all.deb)
dpkg -i "$new" >/dev/null 2>&1
[ "$(tree_sum)" = "$before" ] || fail "reinstall changed providers/ or themes/"
[ "$(sum "$CONF/testext.conf")" = "$conf_sum" ] && [ "$(sum "$STATE/testext.list")" = "$list_sum" ] || fail "reinstall changed the conf or the list"
[ -e "$K/needs-build" ] || fail "reinstall did not set the marker"
ok "a package reinstall leaves add-ons, conf and state alone and sets needs-build"

# ---- 8. keycloak-build warns when built_for differs, and still succeeds
writeconf testext "file://$T/testext-v1.tar.gz" "$sha1" "0.0.1"
keycloak-build > "$T/build-warn.log" 2>&1 || { cat "$T/build-warn.log"; fail "keycloak-build failed with a stale add-on"; }
grep -q "WARNING: add-on 'testext' was built for Keycloak 0.0.1, but $exp is installed" "$T/build-warn.log" || { cat "$T/build-warn.log"; fail "no warning"; }
[ ! -e "$K/needs-build" ] || fail "marker still set"
writeconf testext "file://$T/testext-v1.tar.gz" "$sha1" "$exp"
keycloak-build > "$T/build-quiet.log" 2>&1
! grep -q WARNING "$T/build-quiet.log" || fail "a warning for a matching add-on"
ok "keycloak-build warns (and succeeds) for an add-on built for another version"

# ---- 9. removing the conf removes the files
rm -f "$CONF/testext.conf"
keycloak-extensions sync --dry-run > "$T/dry-rm.log"; grep -q "plan: remove add-on testext" "$T/dry-rm.log" || fail "no removal plan"
[ -f "$K/providers/testext-1.jar" ] || fail "dry run removed files"
keycloak-extensions sync | tee "$T/sync-rm.log"
[ ! -e "$K/providers/testext-1.jar" ] && [ ! -e "$K/themes/testext-theme" ] && [ ! -e "$STATE/testext.list" ] || fail "the removed add-on's files stayed"
[ "$(tree_sum)" = "$base_sum" ] || fail "providers/ and themes/ differ from before the add-ons"
[ -f "$K/providers/host-provider.jar" ] && [ -f "$K/themes/hosttheme/login/theme.properties" ] || fail "the host's own files went away"
keycloak-extensions status | grep -q '^testext' && fail "status still lists the removed add-on"
[ ! -e "$K/needs-build" ] || fail "marker after removal"
! pgrep -f quarkus >/dev/null 2>&1 || fail "keycloak is running"
ok "a removed conf removes its files; the host's own files stay"
echo EXTENSION TESTS PASSED
