#!/usr/bin/env bash
# Checks that keys/keycloak-release-key.gpg contains exactly the primary key listed in keys/FINGERPRINTS.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
want=$(grep -E '^[0-9A-F]{40} ' "$root/keys/FINGERPRINTS" | cut -d' ' -f1 | sort)
have=$(gpg --batch --with-colons --show-keys "$root/keys/keycloak-release-key.gpg" | awk -F: '$1=="pub"{p=1;next} $1=="fpr"&&p{print $10;p=0}' | sort)
[ "$want" = "$have" ] || { echo "keyring differs from keys/FINGERPRINTS" >&2; diff <(echo "$want") <(echo "$have") >&2; exit 1; }
echo "keyring OK ($(echo "$want" | wc -l) key)"
