#!/usr/bin/env bash
# Check that a HAP/APP is signed by the certificate embedded in its profile.
# AppGallery rejects a mismatch with error 1001 ("Profile 和证书不匹配").
# Usage: ./verify-release-signature.sh [path/to/package.hap|.app]
set -euo pipefail

PKG="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/release/joplin-harmony-3.7.0-release-signed.hap}"
DEVECO="${DEVECO_HOME:-/Applications/DevEco-Studio.app/Contents}"
JAVA="$DEVECO/jbr/Contents/Home/bin/java"
SIGN_TOOL="$DEVECO/sdk/default/openharmony/toolchains/lib/hap-sign-tool.jar"

[ -f "$PKG" ] || { echo "package not found: $PKG" >&2; exit 1; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

"$JAVA" -jar "$SIGN_TOOL" verify-app -inFile "$PKG" \
	-outCertChain "$TMP/chain.cer" -outProfile "$TMP/profile.p7b" >/dev/null

python3 -I - "$TMP/profile.p7b" "$TMP/chain.cer" <<'EOF'
import base64
import datetime
import hashlib
import json
import sys

profile_bytes = open(sys.argv[1], 'rb').read()
start = profile_bytes.find(b'{"version-name"')
depth, i = 0, start
while i < len(profile_bytes):
	c = profile_bytes[i:i + 1]
	if c == b'{':
		depth += 1
	elif c == b'}':
		depth -= 1
		if depth == 0:
			break
	i += 1
profile = json.loads(profile_bytes[start:i + 1].decode('utf-8'))
info = profile['bundle-info']
profile_cert = info.get('distribution-certificate') or info.get('development-certificate')
validity = profile.get('validity', {})
fmt = lambda epoch: datetime.datetime.fromtimestamp(epoch).strftime('%Y-%m-%d') if epoch else '?'
print(f"profile      : type={profile.get('type')} distribution={profile.get('app-distribution-type', '-')} "
	f"bundle={info.get('bundle-name')} validity={fmt(validity.get('not-before'))}..{fmt(validity.get('not-after'))}")

chain = open(sys.argv[2], 'r').read()
pems = []
current = []
for line in chain.splitlines():
	if 'BEGIN CERTIFICATE' in line:
		current = [line]
	elif 'END CERTIFICATE' in line:
		current.append(line)
		pems.append('\n'.join(current))
		current = []
	elif current:
		current.append(line)

def fingerprint(pem):
	der = base64.b64decode(''.join(l for l in pem.splitlines() if 'CERTIFICATE' not in l))
	return hashlib.sha256(der).hexdigest().upper().replace(':', '')

want = fingerprint(profile_cert)
print(f"profile cert : {':'.join(want[i:i + 2] for i in range(0, len(want), 2))}")

for pem in pems:
	fp = fingerprint(pem)
	if fp == want:
		print("signing cert : matches the profile certificate")
		sys.exit(0)

print("FAIL: signature certificate does not match the profile (AppGallery error 1001)", file=sys.stderr)
print("chain certs  : " + ', '.join(fingerprint(p)[:16] + '...' for p in pems), file=sys.stderr)
sys.exit(1)
EOF
