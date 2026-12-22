#!/usr/bin/env bash
# Creates LiquidBar's release signing certificate, once.
#
# macOS ties privacy permissions to an app's signing identity. Ad-hoc builds are
# identified by their own hash, so every update lost its permissions. This
# self-signed certificate gives every release the same identity. It is not an
# Apple certificate: Gatekeeper still warns about the first download.
#
# The key lives in its own keychain. That keychain's random password is kept in
# the login keychain and also protects the backup file. Secrets go through
# stdin or the environment, never through arguments or output.
set -euo pipefail

SERVICE="LiquidBar release signing"
KEYCHAIN="${HOME}/Library/Keychains/liquidbar-release.keychain-db"
BACKUP_DIR="${HOME}/Library/Application Support/LiquidBar Signing"
BACKUP="${BACKUP_DIR}/liquidbar-release.p12"

if [[ -e "$KEYCHAIN" || -e "$BACKUP" ]]; then
  echo "error: a release identity already exists. Replacing it would make every user grant permissions again." >&2
  exit 1
fi

umask 077
work="$(mktemp -d "${TMPDIR:-/tmp}/liquidbar-identity.XXXXXX")"
trap 'rm -f "$work/key.pem" "$work/cert.pem"; rmdir "$work"' EXIT

SECRET="$(/usr/bin/openssl rand -hex 32)"
export SECRET
/usr/bin/openssl req -x509 -newkey rsa:3072 -sha256 -nodes -days 7300 \
  -config /dev/stdin -keyout "$work/key.pem" -out "$work/cert.pem" 2>/dev/null <<'CNF'
[req]
distinguished_name = subject
x509_extensions = signing
prompt = no
[subject]
CN = LiquidBar
[signing]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF
mkdir -p "$BACKUP_DIR"
/usr/bin/openssl pkcs12 -export -name LiquidBar -inkey "$work/key.pem" -in "$work/cert.pem" \
  -out "$BACKUP" -passout env:SECRET

/usr/bin/security -i >/dev/null <<SEC
add-generic-password -a liquidbar -s "$SERVICE" -w $SECRET
create-keychain -p $SECRET "$KEYCHAIN"
unlock-keychain -p $SECRET "$KEYCHAIN"
import "$BACKUP" -k "$KEYCHAIN" -P $SECRET -T /usr/bin/codesign
set-key-partition-list -S apple-tool:,apple: -s -k $SECRET "$KEYCHAIN"
lock-keychain "$KEYCHAIN"
SEC

[[ "$(/usr/bin/security find-generic-password -a liquidbar -s "$SERVICE" -w)" == "$SECRET" ]] || {
  echo "error: the keychain password was not stored" >&2; exit 1; }
/usr/bin/security find-certificate -c LiquidBar "$KEYCHAIN" >/dev/null

echo "Certificate SHA-1: $(/usr/bin/openssl x509 -in "$work/cert.pem" -noout -fingerprint -sha1 | cut -d= -f2 | tr -d :)"
echo "Keychain: $KEYCHAIN"
echo "Backup: $BACKUP"
