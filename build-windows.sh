#!/bin/bash
# Windows 판 빌드: dist/win/ClaudePet.exe (Go 크로스 컴파일) + dist/ClaudePet-Setup.exe (NSIS).
#   VERSION=1.2.0 REPO=owner/ClaudePet ./build-windows.sh      필요: go, makensis
set -e
cd "$(dirname "$0")"
VERSION="${VERSION:-$(cat VERSION)}"
if [ -z "$REPO" ]; then
  REPO="$(git remote get-url origin 2>/dev/null | sed -E 's#(git@github.com:|https://github.com/)##; s#\.git$##')"
fi
cd windows
cp ../lines.json .
mkdir -p ../dist/win
GOOS=windows GOARCH=amd64 go build -trimpath \
  -ldflags "-H windowsgui -s -w -X main.version=${VERSION} -X main.updateRepo=${REPO}" \
  -o ../dist/win/ClaudePet.exe .
# macOS 의 makensis 는 UTF-8 로캘이 아니면 bad_alloc 으로 죽음
if [ "$(uname)" = "Darwin" ]; then export LC_ALL=en_US.UTF-8 LANG=en_US.UTF-8; fi
makensis -V2 -DVERSION="${VERSION}" installer.nsi
echo "built Windows v${VERSION} (updates from: ${REPO:-none})"
