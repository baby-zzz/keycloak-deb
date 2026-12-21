#!/usr/bin/env bash
# fetch-verify.sh <version> <outdir>: downloads keycloak-<v>.tar.gz, its .sha1 and .asc from the GitHub release of
# keycloak/keycloak and verifies BOTH: the sha1 published next to the tarball, and the detached signature against the
# pinned key (the signer's primary fingerprint must be in keys/FINGERPRINTS). Fails closed on any mismatch.
set -euo pipefail
v="$1"; out="$2"
[[ "$v" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "bad version '$v'" >&2; exit 1; }
root="$(cd "$(dirname "$0")/.." && pwd)"
"$root/scripts/verify-keyring.sh"
mkdir -p "$out"; cd "$out"
base="https://github.com/keycloak/keycloak/releases/download/$v"
t="keycloak-$v.tar.gz"
for f in "$t" "$t.sha1" "$t.asc"; do curl -fsSL --proto '=https' --tlsv1.2 --retry 3 -O "$base/$f"; done
want=$(tr -d ' \n\r' < "$t.sha1" | cut -c1-40)
[[ "$want" =~ ^[0-9a-f]{40}$ ]] || { echo "the published .sha1 is not a sha1" >&2; exit 1; }
have=$(sha1sum "$t" | cut -d' ' -f1)
[ "$want" = "$have" ] || { echo "sha1 MISMATCH: published $want, downloaded $have" >&2; exit 1; }
echo "$t: sha1 matches the published value ($have)"
gh=$(mktemp -d); trap 'rm -rf "$gh"' EXIT; chmod 700 "$gh"; export GNUPGHOME="$gh"
st=$(gpgv --status-fd 1 --keyring "$root/keys/keycloak-release-key.gpg" "$t.asc" "$t" 2>/dev/null) || { echo "signature check FAILED" >&2; exit 1; }
printf '%s\n' "$st" | grep -q '^\[GNUPG:\] GOODSIG ' || { echo "no good signature" >&2; exit 1; }
primary=$(printf '%s\n' "$st" | awk '$2=="VALIDSIG"{print $NF}')
grep -q "^$primary " "$root/keys/FINGERPRINTS" || { echo "signer '$primary' is not the pinned key" >&2; exit 1; }
echo "$t: signed by pinned key $primary"
