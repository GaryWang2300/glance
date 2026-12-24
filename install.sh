#!/bin/zsh
# Builds Glance, signs it with a certificate that exists only on this Mac, and installs it in /Applications.
# "./install.sh preview" installs a separate "Glance Preview" with its own settings, and leaves Glance alone.
# The same certificate is reused every time, so macOS keeps the permissions you granted.
set -e
name=Glance id=local.glance.app
[[ $1 == preview ]] && name="Glance Preview" id=local.glance.preview
cd "${0:A:h}"
source ./sdk.sh
swift build -c release 2>&1 | grep -E 'error:|Build complete' || true
[[ ${pipestatus[1]} == 0 ]]

sign="$HOME/Library/Application Support/Glance Signing"
chain="$sign/glance.keychain-db"
if [[ ! -f "$sign/identity" ]]; then
  mkdir -p "$sign"; chmod 700 "$sign"
  (umask 077; /usr/bin/openssl rand -hex 24 > "$sign/password")
  pw=$(<"$sign/password"); tmp=$(mktemp -d)
  printf '[req]\ndistinguished_name=dn\nx509_extensions=ext\nprompt=no\n[dn]\nCN=Glance Local Signing\n[ext]\nbasicConstraints=critical,CA:false\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=critical,codeSigning\n' > $tmp/c.cnf
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config $tmp/c.cnf -keyout $tmp/k.pem -out $tmp/c.pem 2>/dev/null
  /usr/bin/openssl pkcs12 -export -inkey $tmp/k.pem -in $tmp/c.pem -out $tmp/i.p12 -passout "pass:$pw"
  security create-keychain -p "$pw" "$chain"
  security unlock-keychain -p "$pw" "$chain"
  security import $tmp/i.p12 -k "$chain" -P "$pw" -T /usr/bin/codesign >/dev/null
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$pw" "$chain" >/dev/null
  /usr/bin/openssl x509 -in $tmp/c.pem -noout -fingerprint -sha1 | sed 's/.*=//;s/://g' > "$sign/identity"
  rm -r $tmp
fi
security unlock-keychain -p "$(<"$sign/password")" "$chain"

app="dist/$name.app"
rm -rf dist; mkdir -p $app/Contents/MacOS $app/Contents/Resources
cp .build/release/Glance $app/Contents/MacOS/
cp Info.plist $app/Contents/
if [[ $name != Glance ]]; then
  plutil -replace CFBundleIdentifier -string $id $app/Contents/Info.plist
  plutil -replace CFBundleName -string $name $app/Contents/Info.plist
  plutil -replace CFBundleDisplayName -string $name $app/Contents/Info.plist
fi
cp .build/checkouts/FluidAudio/LICENSE $app/Contents/Resources/FluidAudio-LICENSE.txt
cp CREDITS.md LICENSE $app/Contents/Resources/
[[ -f AppIcon.icns ]] && cp AppIcon.icns $app/Contents/Resources/
codesign --force --sign "$(<"$sign/identity")" --keychain "$chain" $app
codesign --verify --strict $app

[[ $2 == only ]] && { echo "Built $app, not installed."; exit 0 }      # "./install.sh preview only" is for tests
target="/Applications/$name.app"
if [[ -e $target && $(defaults read $target/Contents/Info CFBundleIdentifier) != $id ]]; then
  echo "Another app is already at $target. Nothing was replaced."; exit 1
fi
pkill -f "^$target/Contents/MacOS/Glance" && sleep 1 || true
rm -rf $target
ditto $app $target
echo "Installed $target"
