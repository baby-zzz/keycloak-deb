#!/usr/bin/env bash
# Prints the newest published (not draft, not pre-release) keycloak/keycloak release of KEYCLOAK_SERIES, e.g. 26.8.3.
# Needs GH_TOKEN (the workflow's github.token is enough: public data).
set -euo pipefail
cd "$(dirname "$0")/.."
. ./config.env
[[ "$KEYCLOAK_SERIES" =~ ^[0-9]+\.[0-9]+$ ]] || { echo "bad KEYCLOAK_SERIES '$KEYCLOAK_SERIES'" >&2; exit 1; }
gh api --paginate 'repos/keycloak/keycloak/releases?per_page=100' --jq '.[]|select(.draft==false and .prerelease==false)|.tag_name' \
  | python3 -I -c '
import re, sys
series = sys.argv[1]
pat = re.compile("^" + re.escape(series) + r"\.([0-9]+)$")
v = [(int(m.group(1)), t.strip()) for t in sys.stdin for m in [pat.match(t.strip())] if m]
if not v: sys.exit("no release in series " + series)
print(max(v)[1])' "$KEYCLOAK_SERIES"
