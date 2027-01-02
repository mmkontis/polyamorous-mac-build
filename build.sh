#!/bin/bash
# Builds Coworker Code.app, installs it to ~/Applications and launches it.
# Signed with the Apple Development identity when present (keeps Keychain and folder grants across rebuilds).
set -euo pipefail
cd "$(dirname "$0")"

# The app's memory guard may end the compiler partway (it did so in releases on 28 Dec 2026). swift build then fails, and the NEXT build of the same
# code says "Build complete" and gives the old program. So without the mark of a build that ended well the objects go first, and a build
# that was cut off, not one with a mistake in the code, is tried again, twice at most.
#
# File by file since 30 Dec 2026, not the whole module at once: 6 minutes of the compiler in place of 13 on GitHub's Macs, where half of the 13
# ran on one core. WHOLE=1 is the old way, and so is the last try.
compile() {
  local ok=.build/release.whole objects=${OBJECTS:-.build/out/Intermediates.noindex/CoworkerCode.build/Release} log t rc how
  mkdir -p .build; log=$(mktemp "${TMPDIR:-/tmp}/cc-build.XXXXXX")
  for t in 1 2 3; do
    [ -f "$ok" ] || rm -rf "${objects:?}"
    how=(-Xswiftc -no-whole-module-optimization -Xswiftc -enable-batch-mode)
    if [ "${WHOLE:-}" = 1 ] || [ $t = 3 ]; then how=(-Xswiftc -whole-module-optimization); fi
    [ -z "${COVERS:-}" ] || how+=(--enable-code-coverage)        # a program that counts what runs in it (publish.sh covers)
    rm -f "$ok"; rc=0; swift build -c release "${how[@]}" 2>&1 | tee "$log" || rc=$?
    if [ $rc = 0 ]; then touch "$ok"; rm -f "$log"; return 0; fi
    if grep -qE '\.swift:[0-9]+:[0-9]+: .{0,12}error:' "$log" || [ $t = 3 ]; then rm -f "$log"; return 1; fi
    echo "The build was cut off. Once more from the start, in ${CUT_WAIT:-60} seconds"; sleep "${CUT_WAIT:-60}"
  done
}
# QUICK=1 (a release, publish.sh): only the files that changed since the last one are compiled again, and those that lean on them, for a release
# is to take three or four minutes (30 Dec 2026). It is swiftc itself: `swift build -c release` compiles the whole module again for one line. The
# kits (Sparkle, SwiftTerm) are those of the last whole build. With another compiler, kit or flag it starts from nothing (three minutes), or when
# .build/quick is gone. That the source also compiles from nothing is seen at GitHub once a day (publish.sh, tests).
quick() {
  local P=${KITS:-$PWD/.build/out/Products/Release} O=$PWD/.build/quick s=$SECONDS j key flags
  [ -f "$P/SwiftTerm.o" ] && [ -d "$P/SwiftTerm.swiftmodule" ] && [ -d "$P/Sparkle.framework" ] || { echo "The kits are not compiled yet"; return 1; }
  flags=(-swift-version 5 -O -g -enable-batch-mode -incremental -module-name CoworkerCode -parse-as-library -target arm64-apple-macos14.0 -I "$P" -F "$P"
    -emit-module -emit-module-path "$O/CoworkerCode.swiftmodule")        # kept: without a place for it a second compile can't lean on the first
  key="$(xcrun swiftc --version 2>&1 | head -1) ${flags[*]} $(cat Package.swift Package.resolved | shasum) $(stat -f %m "$P/SwiftTerm.o")"
  if [ "$key" != "$(cat "$O/key" 2>/dev/null)" ]; then rm -rf "${O:?}"; mkdir -p "$O"; fi
  python3 -I tests/github/filemap.py "$O" Sources/CoworkerCode/*.swift > "$O/map.json" || return 1
  # Twelve cores at most, and fewer when memory is short: one compiler takes about 1 GB. At normal rank: agents' long jobs have a lower one, and at
  # theirs it took twice as long.
  j=$(($(sysctl -n hw.memsize) / 1073741824 * $(memory_pressure -Q | awk '/free percentage/ {print int($5)}') / 100 / 2)); [ $j -gt 12 ] && j=12; [ $j -lt 2 ] && j=2
  touch "$O/began"; [ -f "$O/key" ] || echo "$key" > "$O/key"
  xcrun swiftc "${flags[@]}" -j $j -output-file-map "$O/map.json" -emit-executable -o "$O/CoworkerCode" Sources/CoworkerCode/*.swift "$P/SwiftTerm.o" -framework Sparkle \
    -Xlinker -dead_strip -Xlinker -rpath -Xlinker @executable_path/../Frameworks -Xlinker -rpath -Xlinker @loader_path 2>&1 | tee "$O/log"
  if [ ${PIPESTATUS[0]} != 0 ]; then
    # A mistake in the code leaves the rest as it is. Anything else, and the kept files may be at fault: once more, from nothing.
    grep -qE '\.swift:[0-9]+:[0-9]+: error:' "$O/log" && return 1
    rm -rf "${O:?}"; [ -z "${1:-}" ] || return 1; echo "Once more, from nothing"; quick again; return
  fi
  echo "compiled in $((SECONDS - s)) s on $j cores: $(find "$O" -name '*.o' -newer "$O/began" | wc -l | tr -d ' ') of $(ls Sources/CoworkerCode/*.swift | wc -l | tr -d ' ') files are new"
  # Marked as made with macOS 14's kit, as `swift build` marks it. swiftc writes the kit it has (27.3), and macOS then gives the app the windows
  # and controls of apps made for it, and a click that a check hands to a view does nothing (93 to 103, 30 Dec 2026).
  mkdir -p .build/quick.made; rm -f .build/quick.made/CoworkerCode
  xcrun vtool -set-build-version macos 14.0 14.0 -replace -output .build/quick.made/CoworkerCode "$O/CoworkerCode" && codesign -f -s - .build/quick.made/CoworkerCode || return 1
  [ -d .build/quick.made/Sparkle.framework ] || ditto "$P/Sparkle.framework" .build/quick.made/Sparkle.framework
}
# PREBUILT=<folder>: the program and Sparkle.framework come from there, compiled elsewhere (publish.sh: on GitHub). COMPILE_ONLY=1: no app, only that.
MADE=${PREBUILT:-.build/release}
if [ -n "${PREBUILT:-}" ]; then :
elif [ "${QUICK:-}" = 1 ]; then quick || { echo "error: the quick compile failed"; exit 1; }; MADE=.build/quick.made
else compile; fi
mkdir -p .build; echo "$MADE" > .build/made
[ "$(xcrun vtool -show-build "$MADE/CoworkerCode" | awk '$1 == "sdk" {print $2}')" = 14.0 ] || { echo "error: the program isn't marked as made for macOS 14.0 (quick, above)"; exit 1; }
if [ "${COMPILE_ONLY:-}" = 1 ]; then exit 0; fi

# The brand's icon (docs/brand/kit), every size from its own drawing.
[ -f Resources/CoworkerCode.icns ] || Resources/make-icon-brand.sh

# The version and build number live in version.env; ship.sh raises them (this script alone rebuilds the current number).
VERSION="0.1.0"; BUILD="1"
[ -f version.env ] && source version.env
APP="build/Coworker Code.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$MADE/CoworkerCode" "$APP/Contents/MacOS/CoworkerCode"
# The screen of an iPhone simulator for the chat (PhoneLive.swift): a program of its own, for it uses what Apple's Simulator app does and may break with
# a new Xcode. A second to compile.
mkdir -p "$APP/Contents/Helpers"
xcrun clang -fobjc-arc -O2 -arch arm64 -mmacosx-version-min=14.0 -framework Foundation -framework CoreGraphics -framework IOSurface -framework CoreMedia -framework CoreVideo \
  -framework VideoToolbox -o "$APP/Contents/Helpers/phone-screen" Resources/phone-screen/phone-screen.m
cp Resources/CoworkerCode.icns "$APP/Contents/Resources/CoworkerCode.icns"
cp -R Resources/brand "$APP/Contents/Resources/brand"
# People read "Polyamorous" (Finder, Dock, menu bar, System Settings). The file and the names in Info.plist stay "Coworker Code":
# macOS shows a localized name only when they match the file's, and permissions, updates and data hang on the old ones.
mkdir -p "$APP/Contents/Resources/en.lproj"
printf '"CFBundleName" = "Polyamorous";\n"CFBundleDisplayName" = "Polyamorous";\n' > "$APP/Contents/Resources/en.lproj/InfoPlist.strings"
# Sparkle (Updater.swift): the framework beside the binary, the feed release.sh publishes and its public EdDSA key
# (the private key is in the login keychain, account coworker-code).
mkdir -p "$APP/Contents/Frameworks"
ditto "$MADE/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
FEED_URL="${FEED_URL:-https://media.humanlike.co/coworker-code/appcast.xml}"
ED_KEY="9da3VLNhFcE9ohIWFdlI2dSDZPGHopuM5QMV7c7NvFo="
cat > "$APP/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>co.humanlike.coworker-code</string>
<key>CFBundleName</key><string>Coworker Code</string>
<key>CFBundleDisplayName</key><string>Coworker Code</string>
<key>LSHasLocalizedDisplayName</key><true/>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleExecutable</key><string>CoworkerCode</string>
<key>CFBundleIconFile</key><string>CoworkerCode</string>
<key>CFBundleURLTypes</key><array><dict><key>CFBundleURLName</key><string>co.humanlike.coworker-code.join</string><key>CFBundleURLSchemes</key><array><string>polyamorous</string></array></dict></array>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$BUILD</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSAppleEventsUsageDescription</key><string>Shows the pages of your browsers in the Activity Monitor. Commands your agents run can use it too.</string>
<key>NSCameraUsageDescription</key><string>Safe Cam shows it on your phone while you look. Pages in a chat use it when you start it there. Commands your agents run can use it too.</string>
<key>NSMicrophoneUsageDescription</key><string>Pages in a chat use it when you start it there. Commands your agents run can use it too.</string>
<key>NSHumanReadableCopyright</key><string>One window. All your coding agents.</string>
<key>SUFeedURL</key><string>$FEED_URL</string>
<key>SUPublicEDKey</key><string>$ED_KEY</string>
<key>SUEnableAutomaticChecks</key><true/>
<key>SUAutomaticallyUpdate</key><true/>
<key>SUScheduledCheckInterval</key><integer>3600</integer>
</dict></plist>
PL

IDENTITY="${SIGN_IDENTITY:-LTUWGTWPL6}"   # part of the certificate's name is enough
if security find-identity -v -p codesigning | grep -q "$IDENTITY"; then
  SIGN=(--force --options runtime --sign "$IDENTITY")
  # release.sh: a secure timestamp, which notarization needs.
  [ "${SIGN_TIMESTAMP:-}" = 1 ] && SIGN+=(--timestamp)
else
  SIGN=(--force --sign -)
fi
# Inside out: Sparkle's helpers, then the framework, then the app (no --deep, as Sparkle asks).
FW="$APP/Contents/Frameworks/Sparkle.framework"
codesign "${SIGN[@]}" "$FW/Versions/B/XPCServices/Installer.xpc" >/dev/null 2>&1
codesign "${SIGN[@]}" --preserve-metadata=entitlements "$FW/Versions/B/XPCServices/Downloader.xpc" >/dev/null 2>&1
codesign "${SIGN[@]}" "$FW/Versions/B/Autoupdate" >/dev/null 2>&1
codesign "${SIGN[@]}" "$FW/Versions/B/Updater.app" >/dev/null 2>&1
codesign "${SIGN[@]}" "$FW" >/dev/null 2>&1
codesign "${SIGN[@]}" --identifier co.humanlike.coworker-code.phone-screen "$APP/Contents/Helpers/phone-screen" >/dev/null
# With the right to ask for the camera and the microphone (PageCamera.swift): under the hardened runtime macOS refuses without asking otherwise.
codesign "${SIGN[@]}" --entitlements Resources/CoworkerCode.entitlements "$APP" >/dev/null

# NO_INSTALL=1: stop here, with the signed app in build/ (installing quits the running copy and its sessions).
if [ "${NO_INSTALL:-}" = 1 ]; then echo "Built Coworker Code $VERSION ($BUILD) at $(pwd)/$APP"; exit 0; fi

DEST="$HOME/Applications"; mkdir -p "$DEST"
# The installed GUI can have preference arguments such as -lastSelection accounts.
# Developer runs and MCP helpers pass a -- flag and must stay running.
installed_app_pids() {
  ps -axww -o pid= -o command= | awk -v executable="$DEST/Coworker Code.app/Contents/MacOS/CoworkerCode" '
    {
      pid = $1
      sub(/^[[:space:]]*[0-9]+[[:space:]]+/, "")
      if ($0 == executable) { print pid; next }
      if (index($0, executable " ") != 1) next
      arguments = substr($0, length(executable) + 2)
      if (arguments !~ /(^|[[:space:]])--/) print pid
    }'
}
# A downloaded update waits here for the app to quit, and would install itself over this build: drop it first
# (Sparkle downloads it again if it is still newer).
rm -rf "$HOME/Library/Caches/co.humanlike.coworker-code/org.sparkle-project.Sparkle/Installation"
for pid in $(installed_app_pids); do
  kill -TERM "$pid" 2>/dev/null || true
done
for attempt in {1..20}; do
  if [ -z "$(installed_app_pids)" ]; then break; fi
  sleep 0.25
done
if [ -n "$(installed_app_pids)" ]; then
  printf '%s\n' 'Coworker Code did not quit. The installed app was left in place.' >&2
  exit 1
fi
rm -rf "$DEST/Coworker Code.app"
cp -R "$APP" "$DEST/Coworker Code.app"
[ "${NO_OPEN:-}" = 1 ] || open "$DEST/Coworker Code.app"
echo "Installed Coworker Code $VERSION ($BUILD) to $DEST/Coworker Code.app"
