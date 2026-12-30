#!/bin/zsh
# Build the WebTest iOS client.
#
# Default build produces an UNSIGNED app bundle at build/WebTest.app.
# Re-sign it with your own certificate / provisioning profile before
# installing on a physical device (ESign, AltStore, Xcode, or --install
# with SIGN_IDENTITY below).
#
#   ./build_webtest.sh              # compile + bundle (unsigned)
#   ./build_webtest.sh --ipa        # also package dist/WebTest-unsigned.ipa
#   ./build_webtest.sh --install    # install to a connected device (signed)
#
# Optional signing environment variables:
#   SIGN_IDENTITY="Apple Development: Your Name (TEAMID)"
#   PROVISIONING_PROFILE=/path/to/profile.mobileprovision
#   ENTITLEMENTS=/path/to/entitlements.plist
#   UDID=<device-udid>              # required for --install
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$PWD"
APP="$ROOT/build/WebTest.app"
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
UDID="${UDID:-}"
SIGN_IDENTITY="${SIGN_IDENTITY:-}"
PROVISIONING_PROFILE="${PROVISIONING_PROFILE:-}"
ENTITLEMENTS="${ENTITLEMENTS:-}"
DO_IPA=0
DO_INSTALL=0

for arg in "$@"; do
  case "$arg" in
    --ipa) DO_IPA=1 ;;
    --install) DO_INSTALL=1 ;;
    *) echo "webtest: unknown option: $arg" >&2; exit 2 ;;
  esac
done

mkdir -p "$ROOT/build"
echo "webtest: compiling with $SDK"
xcrun --sdk iphoneos swiftc -swift-version 5 -module-name WebTest \
  -target arm64-apple-ios17.0 -sdk "$SDK" -O -parse-as-library \
  "$ROOT"/Sources/*.swift -o "$ROOT/build/WebTest" \
  -framework UIKit -framework WebKit -framework Foundation

rm -rf "$APP"
mkdir -p "$APP"
cp "$ROOT/build/WebTest" "$APP/WebTest"
cp "$ROOT/Info.plist" "$APP/Info.plist"
printf 'APPL????' > "$APP/PkgInfo"

if [ -n "$SIGN_IDENTITY" ]; then
  if [ -n "$PROVISIONING_PROFILE" ]; then
    [ -f "$PROVISIONING_PROFILE" ] || { echo "webtest: profile not found: $PROVISIONING_PROFILE" >&2; exit 1; }
    cp "$PROVISIONING_PROFILE" "$APP/embedded.mobileprovision"
  fi
  if [ -n "$ENTITLEMENTS" ]; then
    [ -f "$ENTITLEMENTS" ] || { echo "webtest: entitlements not found: $ENTITLEMENTS" >&2; exit 1; }
    codesign -f -s "$SIGN_IDENTITY" --entitlements "$ENTITLEMENTS" --timestamp=none "$APP"
  else
    codesign -f -s "$SIGN_IDENTITY" --timestamp=none "$APP"
  fi
  codesign --verify --deep --strict "$APP"
  echo "webtest: signed $APP"
else
  echo "webtest: built unsigned $APP"
  echo "webtest: re-sign with your own certificate/provisioning profile before installing"
fi

if [ "$DO_IPA" = "1" ]; then
  IPA="$ROOT/dist/WebTest-unsigned.ipa"
  if [ -n "$SIGN_IDENTITY" ]; then
    IPA="$ROOT/dist/WebTest.ipa"
  fi
  rm -rf "$ROOT/build/ipa"
  mkdir -p "$ROOT/dist" "$ROOT/build/ipa/Payload"
  cp -R "$APP" "$ROOT/build/ipa/Payload/WebTest.app"
  rm -f "$IPA"
  (cd "$ROOT/build/ipa" && zip -qry "$IPA" Payload)
  echo "webtest: ipa -> $IPA"
fi

if [ "$DO_INSTALL" = "1" ]; then
  if [ -z "$UDID" ]; then
    echo "webtest: set UDID=<device-udid> for --install" >&2
    exit 1
  fi
  if [ -z "$SIGN_IDENTITY" ]; then
    echo "webtest: --install requires SIGN_IDENTITY (and a matching provisioning profile)" >&2
    exit 1
  fi
  if [ ! -f "$APP/embedded.mobileprovision" ]; then
    echo "webtest: --install requires PROVISIONING_PROFILE" >&2
    exit 1
  fi
  xcrun devicectl device install app --device "$UDID" "$APP"
fi
