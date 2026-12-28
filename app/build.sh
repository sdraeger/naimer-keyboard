#!/bin/bash
# Builds "Naimer Keyboard.app" from these sources into build/ and zips it (Apple silicon, macOS 14 or later, Xcode CLT for swiftc).
#   ./build.sh VERSION [IDENTITY]
#   ./build.sh --create-cert [CERT_NAME]
#
# When IDENTITY is omitted, build.sh automatically uses the persistent "Naimer Keyboard Local" certificate from your login
# Keychain if present (so macOS preserves Accessibility permission across local rebuilds), and falls back to ad-hoc "-".
set -euo pipefail
cd "$(dirname "$0")"

DEFAULT_CERT="Naimer Keyboard Local"

create_local_cert() {
    local name="${1:-$DEFAULT_CERT}"
    if security find-identity -v -p codesigning 2>/dev/null | grep -Fq "\"$name\""; then
        echo "Certificate \"$name\" already exists in your login Keychain."
        exit 0
    fi
    command -v openssl >/dev/null 2>&1 || { echo "error: openssl not found" >&2; exit 1; }
    local tmp
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    cat > "$tmp/cert.cfg" <<EOF
[req]
distinguished_name = dn
x509_extensions = v3_req
prompt = no
[dn]
CN = $name
[v3_req]
keyUsage = digitalSignature
extendedKeyUsage = codeSigning
basicConstraints = CA:FALSE
EOF
    openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
        -keyout "$tmp/key.pem" -out "$tmp/cert.pem" -config "$tmp/cert.cfg" 2>/dev/null
    openssl pkcs12 -export -legacy -out "$tmp/cert.p12" -inkey "$tmp/key.pem" -in "$tmp/cert.pem" \
        -passout pass:naimer-local 2>/dev/null
    security import "$tmp/cert.p12" -k ~/Library/Keychains/login.keychain-db \
        -P naimer-local -T /usr/bin/codesign >/dev/null
    echo "Imported \"$name\" into your login Keychain."
    echo "Next: open Keychain Access -> login -> \"$name\" -> Trust -> set Code Signing to Always Trust."
    echo "Then run: ./app/build.sh <VERSION> (it will sign with \"$name\" automatically)."
    exit 0
}

if [[ "${1:-}" == "--create-cert" ]]; then
    create_local_cert "${2:-$DEFAULT_CERT}"
fi

VERSION=${1:?usage: build.sh VERSION [IDENTITY] | build.sh --create-cert [CERT_NAME]}
if [[ -n "${2:-}" ]]; then
    IDENTITY="$2"
elif security find-identity -v -p codesigning 2>/dev/null | grep -Fq "\"$DEFAULT_CERT\""; then
    IDENTITY="$DEFAULT_CERT"
else
    IDENTITY="-"
fi

APP="build/Naimer Keyboard.app"
command -v swiftc >/dev/null 2>&1 || { echo "error: swiftc not found; install the Xcode command line tools: xcode-select --install" >&2; exit 1; }
rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
if [[ -f Resources/AppIcon.icns ]]; then cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"; fi
if [[ -f ../scripts/manage_models.py ]]; then cp ../scripts/manage_models.py "$APP/Contents/Resources/manage_models.py"; fi
if [[ -f ../docs/drill.html ]]; then cp ../docs/drill.html "$APP/Contents/Resources/drill.html"; fi
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 -module-name NaimerKeyboard \
  Sources/Core/*.swift Sources/Tap/*.swift Sources/App/*.swift \
  -framework Cocoa -framework Carbon -framework ApplicationServices -o "$APP/Contents/MacOS/Naimer Keyboard"
sed -e "s/@VERSION@/$VERSION/g" Info.plist > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" >/dev/null
codesign --force --options runtime --entitlements entitlements.plist --sign "$IDENTITY" --identifier com.jacknaimer.naimer-keyboard "$APP"
codesign --verify --strict "$APP"
(cd build && ditto -c -k --keepParent "Naimer Keyboard.app" naimer-keyboard-app.zip)
echo "built build/naimer-keyboard-app.zip (signed with: $IDENTITY)"
if [[ "$IDENTITY" == "-" ]]; then
    echo "tip: run ./app/build.sh --create-cert once to keep Accessibility permission across rebuilds"
fi
