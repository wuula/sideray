#!/usr/bin/env bash
# One-time (per project, not per machine): create the self-signed "SideRay Release" code-signing identity
# that signs every published build.
#
# Why one fixed identity: macOS ties Screen Recording / Accessibility / Microphone grants to the app's
# signature. If each release were signed differently (or ad-hoc), every update would look like a new app and
# users would have to grant everything again. Same certificate → grants survive updates.
#
# It does NOT make Gatekeeper trust the app (that needs a paid Developer ID + notarization); users still
# approve the first launch once in System Settings → Privacy & Security → "Open Anyway".
#
# Usage: scripts/create-release-cert.sh [output-dir]     (default: ~/.sideray-release, never inside the repo)
# Then:  gh secret set MACOS_CERT_P12      < <dir>/SideRay-Release.p12.base64
#        gh secret set MACOS_CERT_PASSWORD < <dir>/p12-password.txt
# Back up the .p12 and password (password manager). Losing them means a new certificate → every user has
# to re-grant permissions once.
set -euo pipefail

NAME="SideRay Release"
OUT="${1:-$HOME/.sideray-release}"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
REPO="$(cd "$(dirname "$0")/.." && pwd)"

case "$(cd "$(dirname "$OUT")" 2>/dev/null && pwd)/$(basename "$OUT")" in
  "$REPO"|"$REPO"/*) echo "refusing to write the private key inside the repository: $OUT" >&2; exit 1 ;;
esac
if [[ -e "$OUT/SideRay-Release.p12" ]]; then
  echo "$OUT/SideRay-Release.p12 already exists — keep using it (a new one would reset users' permissions)." >&2
  exit 1
fi

umask 077
mkdir -p "$OUT"
chmod 700 "$OUT"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
PASS="$(openssl rand -hex 24)"

# 20 years: changing the certificate later costs every user a permission re-grant.
openssl req -x509 -newkey rsa:3072 -nodes -days 7300 \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" -subj "/CN=$NAME" \
  -addext "basicConstraints=critical,CA:false" \
  -addext "keyUsage=critical,digitalSignature" \
  -addext "extendedKeyUsage=critical,codeSigning" 2>/dev/null

# -legacy: OpenSSL 3 defaults to PKCS#12 ciphers that `security import` can't read.
LEGACY=""
openssl pkcs12 -help 2>&1 | grep -q -- "-legacy" && LEGACY="-legacy"
openssl pkcs12 -export $LEGACY -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
  -name "$NAME" -out "$OUT/SideRay-Release.p12" -passout "pass:$PASS"
printf '%s' "$PASS" > "$OUT/p12-password.txt"
base64 -i "$OUT/SideRay-Release.p12" | tr -d '\n' > "$OUT/SideRay-Release.p12.base64"
cp "$TMP/cert.pem" "$OUT/SideRay-Release.cer.pem"   # public part only; fine to share

# Also usable for local release builds: SIDERAY_SIGN_IDENTITY="SideRay Release" scripts/build-app.sh
if ! security find-identity -p codesigning | grep -q "\"$NAME\""; then
  security import "$OUT/SideRay-Release.p12" -k "$KEYCHAIN" -P "$PASS" -T /usr/bin/codesign >/dev/null
  echo "imported \"$NAME\" into the login keychain."
fi

cat <<EOF

Created in $OUT (private — do not commit, do not share):
  SideRay-Release.p12          certificate + private key
  p12-password.txt             its password
  SideRay-Release.p12.base64   the same .p12 as one line, for the GitHub secret

Next:
  1. Back up SideRay-Release.p12 and the password (e.g. a password manager).
  2. Add the two repository secrets (Settings → Secrets and variables → Actions, or with gh):
       gh secret set MACOS_CERT_P12      < "$OUT/SideRay-Release.p12.base64"
       gh secret set MACOS_CERT_PASSWORD < "$OUT/p12-password.txt"
  3. Release: git tag v0.1.0 && git push origin v0.1.0   (the workflow builds, signs and publishes the release)
EOF
