#!/usr/bin/env bash
set -euo pipefail
umask 077
: "${ANDROID_KEYSTORE_BASE64:?}" "${ANDROID_KEYSTORE_PASSWORD:?}" "${ANDROID_KEY_ALIAS:?}" "${ANDROID_KEY_PASSWORD:?}" "${ANDROID_CERT_SHA256:?}"
tools="${ANDROID_HOME:?}/build-tools/36.0.0"
apk=build/app/outputs/flutter-apk/app-release.apk
out="build/packages/ArkNovel-${1:?}-android-arm64.apk"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
printf '%s' "$ANDROID_KEYSTORE_BASE64" | base64 -d > "$tmp/release.keystore"
unset ANDROID_KEYSTORE_BASE64

# 构建过程接触不到正式密钥。只把重新签名且证书匹配的文件放进上传目录。
"$tools/apksigner" sign --ks "$tmp/release.keystore" --ks-key-alias "$ANDROID_KEY_ALIAS" \
  --ks-pass env:ANDROID_KEYSTORE_PASSWORD --key-pass env:ANDROID_KEY_PASSWORD \
  --out "$tmp/release.apk" "$apk"
"$tools/apksigner" verify --verbose --print-certs "$tmp/release.apk" > "$tmp/cert"
actual=$(sed -n 's/^Signer #1 certificate SHA-256 digest: //p' "$tmp/cert")
expected=$(printf '%s' "$ANDROID_CERT_SHA256" | tr -d ': ' | tr 'A-F' 'a-f')
if ! [[ "$expected" =~ ^[a-f0-9]{64}$ && "$actual" == "$expected" ]] || grep -qi 'CN=Android Debug' "$tmp/cert"; then
  echo 'Android 正式签名不匹配或使用了调试证书' >&2
  exit 1
fi
unzip -Z1 "$tmp/release.apk" > "$tmp/list"
grep -Fxq 'lib/arm64-v8a/libapp.so' "$tmp/list"
grep -Fxq 'assets/Real-ESRGAN-LICENSE.txt' "$tmp/list"
mkdir -p build/packages
mv "$tmp/release.apk" "$out"
