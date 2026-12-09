#!/bin/bash
# Mac 판 빌드 + 패키징.
#   VERSION=1.2.0 REPO=owner/ClaudePet ./build.sh
# 결과: ClaudePet.app, dist/ClaudePet-mac.zip (앱 안 자동 업데이트용), dist/ClaudePet-mac.dmg (사람이 설치용)
set -e
cd "$(dirname "$0")"
VERSION="${VERSION:-$(cat VERSION)}"
# 업데이트 확인할 GitHub 저장소: 지정 안 하면 git origin 에서 읽음
if [ -z "$REPO" ]; then
  REPO="$(git remote get-url origin 2>/dev/null | sed -E 's#(git@github.com:|https://github.com/)##; s#\.git$##')"
fi

rm -rf ClaudePet.app
mkdir -p ClaudePet.app/Contents/MacOS ClaudePet.app/Contents/Resources
swiftc -O main.swift Updater.swift Converter.swift ChatPanel.swift WhatsNew.swift AIConnect.swift -o ClaudePet.app/Contents/MacOS/ClaudePet
cp lines.json ClaudePet.app/Contents/Resources/
cat > ClaudePet.app/Contents/Info.plist <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>local.claudepet</string>
  <key>CFBundleName</key><string>ClaudePet</string>
  <key>CFBundleExecutable</key><string>ClaudePet</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>ClaudePetRepo</key><string>${REPO}</string>
  <key>LSUIElement</key><true/>
</dict></plist>
EOF
# 서명: 항상 같은 자체 서명 인증서로 서명해야 macOS 가 업데이트 후에도 같은 앱으로 알아보고
# 손쉬운 사용 권한을 유지함. 인증서가 없으면 ad-hoc (권한이 빌드마다 풀림).
SIGN_P12="${SIGN_P12:-.signing/signing.p12}"
if [ -f "$SIGN_P12" ]; then
  SIGN_P12_PASSWORD="${SIGN_P12_PASSWORD:-$(cat .signing/p12.password 2>/dev/null)}"
  KC="${TMPDIR:-/tmp}/claudepet-sign-$$.keychain-db"; KPW="$(openssl rand -hex 8)"
  security create-keychain -p "$KPW" "$KC" && security unlock-keychain -p "$KPW" "$KC"
  security import "$SIGN_P12" -k "$KC" -P "$SIGN_P12_PASSWORD" -T /usr/bin/codesign >/dev/null
  security set-key-partition-list -S apple-tool:,apple: -s -k "$KPW" "$KC" >/dev/null
  CERT_SHA1="$(security find-certificate -c "ClaudePet Self-Signed" -Z "$KC" | awk '/SHA-1/{print $3}')"
  # CI 의 codesign 은 검색 목록에 있는 키체인에서만 인증서를 찾음 → 서명하는 동안만 추가하고 원래대로 돌려놓음
  ORIG_KCS="$(security list-keychains -d user | xargs)"
  security list-keychains -d user -s "$KC" $ORIG_KCS
  codesign --force --keychain "$KC" -s "$CERT_SHA1" ClaudePet.app || { security list-keychains -d user -s $ORIG_KCS; exit 1; }
  security list-keychains -d user -s $ORIG_KCS
  security delete-keychain "$KC"
else
  echo "warning: no signing certificate, using ad-hoc signature" >&2
  codesign --force -s - ClaudePet.app
fi

# 패키징
mkdir -p dist
rm -f dist/ClaudePet-mac.zip dist/ClaudePet-mac.dmg
ditto -c -k --keepParent ClaudePet.app dist/ClaudePet-mac.zip
rm -rf dist/dmg && mkdir -p dist/dmg
cp -R ClaudePet.app dist/dmg/
ln -s /Applications dist/dmg/Applications
cat > "dist/dmg/Install Claude Code hooks.command" <<'EOF'
#!/bin/zsh
# ClaudePet 이 Claude Code 상태에 반응하도록 ~/.claude/settings.json 에 훅을 추가 (원본은 .bak-claudepet 로 백업)
APP="/Applications/ClaudePet.app"
[ -d "$APP" ] || APP="$(dirname "$0")/ClaudePet.app"
"$APP/Contents/MacOS/ClaudePet" --install-hooks
echo "Done. You can close this window."
EOF
chmod +x "dist/dmg/Install Claude Code hooks.command"
hdiutil create -volname ClaudePet -srcfolder dist/dmg -ov -format UDZO dist/ClaudePet-mac.dmg >/dev/null
rm -rf dist/dmg
echo "built ClaudePet.app v${VERSION} (updates from: ${REPO:-none})"
