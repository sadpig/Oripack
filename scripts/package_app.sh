#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

# Optional --bump [patch|minor|major]
while [[ $# -gt 0 ]]; do
  case "$1" in
    --bump)
      if [[ $# -lt 2 ]]; then
        echo "Error: --bump requires patch|minor|major" >&2
        exit 1
      fi
      bash "$ROOT_DIR/scripts/version.sh" bump "$2"
      shift 2
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

chmod +x "$ROOT_DIR/scripts/version.sh"
bash "$ROOT_DIR/scripts/version.sh" sync

VERSION_INFO="$(bash "$ROOT_DIR/scripts/version.sh" current)"
MARKETING_VERSION="$(echo "$VERSION_INFO" | sed -n 's/.*VERSION=\([^ ]*\).*/\1/p')"
BUILD_NUMBER="$(echo "$VERSION_INFO" | sed -n 's/.*BUILD=\([^ ]*\).*/\1/p')"
GIT_SHA="$(echo "$VERSION_INFO" | sed -n 's/.*SHA=\([^ ]*\).*/\1/p')"
MARKETING_VERSION="${MARKETING_VERSION:-1.1.0}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
GIT_SHA="${GIT_SHA:-dev}"

APP_NAME="Oripack"
EXECUTABLE_NAME="OripackApp"
CLI_NAME="OripackCLI"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/${APP_NAME}.app"
STAGING_DIR="$(mktemp -d /tmp/oripack_stage.XXXXXX)"
trap 'rm -rf "$STAGING_DIR"' EXIT
STAGE_BUNDLE="$STAGING_DIR/${APP_NAME}.app"
CONTENTS_DIR="$STAGE_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
PLUGINS_DIR="$CONTENTS_DIR/PlugIns"
APPEX_BUNDLE="$PLUGINS_DIR/OripackFinderSync.appex"
APPEX_CONTENTS="$APPEX_BUNDLE/Contents"
APPEX_MACOS="$APPEX_CONTENTS/MacOS"
APPEX_RESOURCES="$APPEX_CONTENTS/Resources"
ICON_SRC="$ROOT_DIR/branding/oripack/Oripack.icns"
FINDER_ENTITLEMENTS="$ROOT_DIR/scripts/FinderSync.entitlements"

echo "[1/6] Building Release binaries ($EXECUTABLE_NAME & $CLI_NAME) v$MARKETING_VERSION ($BUILD_NUMBER)..."
swift build -c release --product "$EXECUTABLE_NAME"
swift build -c release --product "$CLI_NAME"

BIN_PATH="$ROOT_DIR/.build/release/$EXECUTABLE_NAME"
CLI_PATH="$ROOT_DIR/.build/release/$CLI_NAME"
if [[ ! -x "$BIN_PATH" || ! -x "$CLI_PATH" ]]; then
  echo "Error: Release binaries not found." >&2
  exit 1
fi

if [[ ! -f "$ICON_SRC" ]]; then
  echo "Error: App icon not found at $ICON_SRC" >&2
  exit 1
fi

echo "[2/6] Compiling OripackFinderSync.appex..."
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR" "$APPEX_MACOS" "$APPEX_RESOURCES"

swiftc -O -parse-as-library \
  -module-name OripackFinderSync \
  -Xlinker -e -Xlinker _NSExtensionMain \
  -framework Cocoa \
  -framework FinderSync \
  "$ROOT_DIR/Sources/OripackFinderSync/FinderSync.swift" \
  -o "$APPEX_MACOS/OripackFinderSync"

chmod +x "$APPEX_MACOS/OripackFinderSync"
cp "$ICON_SRC" "$APPEX_RESOURCES/Oripack.icns"
if [[ -f "$ROOT_DIR/branding/oripack/oripack-menubar-template.png" ]]; then
  cp "$ROOT_DIR/branding/oripack/oripack-menubar-template.png" "$APPEX_RESOURCES/oripack-menubar-template.png"
fi
if [[ -f "$ROOT_DIR/branding/oripack/oripack-menubar-template@2x.png" ]]; then
  cp "$ROOT_DIR/branding/oripack/oripack-menubar-template@2x.png" "$APPEX_RESOURCES/oripack-menubar-template@2x.png"
fi

cat > "$APPEX_CONTENTS/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>折匣访达扩展</string>
    <key>CFBundleExecutable</key>
    <string>OripackFinderSync</string>
    <key>CFBundleIconFile</key>
    <string>Oripack</string>
    <key>CFBundleIdentifier</key>
    <string>com.oripack.app.FinderSync</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>OripackFinderSync</string>
    <key>CFBundlePackageType</key>
    <string>XPC!</string>
    <key>CFBundleShortVersionString</key>
    <string>${MARKETING_VERSION}</string>
    <key>CFBundleSupportedPlatforms</key>
    <array>
        <string>MacOSX</string>
    </array>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>DTPlatformName</key>
    <string>macosx</string>
    <key>OripackGitCommit</key>
    <string>${GIT_SHA}</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSExtension</key>
    <dict>
        <key>NSExtensionAttributes</key>
        <dict/>
        <key>NSExtensionPointIdentifier</key>
        <string>com.apple.FinderSync</string>
        <key>NSExtensionPrincipalClass</key>
        <string>OripackFinderSync</string>
    </dict>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
PLIST

echo "[3/6] Assembling Oripack.app bundle..."
cp "$BIN_PATH" "$MACOS_DIR/$EXECUTABLE_NAME"
cp "$CLI_PATH" "$MACOS_DIR/$CLI_NAME"
chmod +x "$MACOS_DIR/$EXECUTABLE_NAME" "$MACOS_DIR/$CLI_NAME"
cp "$ICON_SRC" "$RESOURCES_DIR/Oripack.icns"

printf 'APPL????' > "$CONTENTS_DIR/PkgInfo"

cat > "$CONTENTS_DIR/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>折匣 Oripack</string>
    <key>CFBundleExecutable</key>
    <string>OripackApp</string>
    <key>CFBundleIconFile</key>
    <string>Oripack</string>
    <key>CFBundleIdentifier</key>
    <string>com.oripack.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>zh_CN</string>
        <string>en</string>
    </array>
    <key>CFBundleName</key>
    <string>Oripack</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${MARKETING_VERSION}</string>
    <key>CFBundleSupportedPlatforms</key>
    <array>
        <string>MacOSX</string>
    </array>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>DTPlatformName</key>
    <string>macosx</string>
    <key>OripackGitCommit</key>
    <string>${GIT_SHA}</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key>
            <string>com.oripack.app.url</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>oripack</string>
            </array>
        </dict>
    </array>
    <key>NSServices</key>
    <array>
        <dict>
            <key>NSMenuItem</key>
            <dict>
                <key>default</key>
                <string>折匣：直接解压</string>
            </dict>
            <key>NSMessage</key>
            <string>serviceExtract</string>
            <key>NSPortName</key>
            <string>Oripack</string>
            <key>NSRequiredContext</key>
            <dict>
                <key>NSApplicationIdentifier</key>
                <string>com.apple.finder</string>
            </dict>
            <key>NSSendFileTypes</key>
            <array>
                <string>public.item</string>
            </array>
        </dict>
        <dict>
            <key>NSMenuItem</key>
            <dict>
                <key>default</key>
                <string>折匣：压缩为 ZIP</string>
            </dict>
            <key>NSMessage</key>
            <string>serviceCompressZip</string>
            <key>NSPortName</key>
            <string>Oripack</string>
            <key>NSRequiredContext</key>
            <dict>
                <key>NSApplicationIdentifier</key>
                <string>com.apple.finder</string>
            </dict>
            <key>NSSendFileTypes</key>
            <array>
                <string>public.item</string>
            </array>
        </dict>
        <dict>
            <key>NSMenuItem</key>
            <dict>
                <key>default</key>
                <string>折匣：极速压缩为 ORI</string>
            </dict>
            <key>NSMessage</key>
            <string>serviceCompressOri</string>
            <key>NSPortName</key>
            <string>Oripack</string>
            <key>NSRequiredContext</key>
            <dict>
                <key>NSApplicationIdentifier</key>
                <string>com.apple.finder</string>
            </dict>
            <key>NSSendFileTypes</key>
            <array>
                <string>public.item</string>
            </array>
        </dict>
    </array>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Oripack Archive</string>
            <key>CFBundleTypeRole</key>
            <string>Editor</string>
            <key>LSHandlerRank</key>
            <string>Owner</string>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>ori</string>
                <string>oriv</string>
                <string>oriz</string>
                <string>oribwt</string>
                <string>lz4</string>
            </array>
        </dict>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Standard Archive</string>
            <key>CFBundleTypeRole</key>
            <string>Editor</string>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>7z</string>
                <string>zip</string>
                <string>tar</string>
                <string>zst</string>
                <string>zstd</string>
                <string>tzst</string>
                <string>gz</string>
                <string>tgz</string>
                <string>bz2</string>
                <string>tbz2</string>
                <string>tbz</string>
                <string>xz</string>
                <string>txz</string>
                <string>lz</string>
                <string>tlz</string>
                <string>br</string>
                <string>lrz</string>
                <string>aar</string>
                <string>sz</string>
                <string>snappy</string>
                <string>wim</string>
                <string>dmg</string>
                <string>iso</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
PLIST

echo "[4/6] Signing bundle (strict bottom-up without --deep)..."
xattr -cr "$STAGE_BUNDLE"
SIGN_IDENTITY="-"
CODESIGN_EXTRA=()
if security find-identity -v -p codesigning 2>/dev/null | grep -q "Developer ID Application: Wei Tan (DWR5AEJSYY)"; then
  if codesign --force --sign "Developer ID Application: Wei Tan (DWR5AEJSYY)" --timestamp=none "$MACOS_DIR/$CLI_NAME" 2>/dev/null; then
    SIGN_IDENTITY="Developer ID Application: Wei Tan (DWR5AEJSYY)"
    CODESIGN_EXTRA=(--timestamp=none)
  fi
fi

if [[ "$SIGN_IDENTITY" == "-" ]]; then
  codesign --force --sign - "$MACOS_DIR/$CLI_NAME"
fi
codesign --force --sign "$SIGN_IDENTITY" "${CODESIGN_EXTRA[@]}" "$MACOS_DIR/$EXECUTABLE_NAME"
codesign --force --sign "$SIGN_IDENTITY" "${CODESIGN_EXTRA[@]}" --entitlements "$FINDER_ENTITLEMENTS" "$APPEX_BUNDLE"
codesign --force --sign "$SIGN_IDENTITY" "${CODESIGN_EXTRA[@]}" "$STAGE_BUNDLE"
echo "Signed with identity: $SIGN_IDENTITY"

mkdir -p "$DIST_DIR"
rm -rf "$APP_BUNDLE"
ditto "$STAGE_BUNDLE" "$APP_BUNDLE"

echo "[5/6] Installing Oripack.app..."
INSTALL_TARGET="/Applications/Oripack.app"
if rm -rf "$INSTALL_TARGET" 2>/dev/null && ditto "$STAGE_BUNDLE" "$INSTALL_TARGET" 2>/dev/null; then
  echo "Installed to $INSTALL_TARGET"
else
  mkdir -p "$HOME/Applications"
  INSTALL_TARGET="$HOME/Applications/Oripack.app"
  rm -rf "$INSTALL_TARGET"
  ditto "$STAGE_BUNDLE" "$INSTALL_TARGET"
  echo "Installed to $INSTALL_TARGET (fallback due to /Applications permissions)"
fi

INSTALLED_CLI="$INSTALL_TARGET/Contents/MacOS/OripackCLI"

echo "[6/6] Installing Finder Quick Actions & registering FinderSync..."
SERVICES_DIR="$HOME/Library/Services"
mkdir -p "$SERVICES_DIR"

install_quick_action() {
  local title="$1"
  local cmd="$2"
  local wf_dir="$SERVICES_DIR/${title}.workflow/Contents"
  rm -rf "$SERVICES_DIR/${title}.workflow"
  mkdir -p "$wf_dir"

  cat > "$wf_dir/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>NSServices</key>
    <array>
        <dict>
            <key>NSBackgroundColorName</key>
            <string>background</string>
            <key>NSIconName</key>
            <string>NSActionTemplate</string>
            <key>NSMenuItem</key>
            <dict>
                <key>default</key>
                <string>${title}</string>
            </dict>
            <key>NSMessage</key>
            <string>runWorkflowAsService</string>
            <key>NSRequiredContext</key>
            <dict>
                <key>NSApplicationIdentifier</key>
                <string>com.apple.finder</string>
            </dict>
            <key>NSSendFileTypes</key>
            <array>
                <string>public.item</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
PLIST

  cat > "$wf_dir/document.wflow" <<WFLOW
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>AMApplicationBuild</key>
    <string>523</string>
    <key>AMApplicationVersion</key>
    <string>2.10</string>
    <key>AMDocumentVersion</key>
    <string>2</string>
    <key>actions</key>
    <array>
        <dict>
            <key>action</key>
            <dict>
                <key>AMAccepts</key>
                <dict>
                    <key>Container</key>
                    <string>List</string>
                    <key>Optional</key>
                    <true/>
                    <key>Types</key>
                    <array>
                        <string>com.apple.cocoa.string</string>
                    </array>
                </dict>
                <key>AMActionVersion</key>
                <string>2.0.3</string>
                <key>AMApplication</key>
                <array>
                    <string>Automator</string>
                </array>
                <key>AMParameterProperties</key>
                <dict>
                    <key>COMMAND_STRING</key>
                    <dict/>
                    <key>CheckedForUserDefaultShell</key>
                    <dict/>
                    <key>inputMethod</key>
                    <dict/>
                    <key>shell</key>
                    <dict/>
                    <key>source</key>
                    <dict/>
                </dict>
                <key>AMProvides</key>
                <dict>
                    <key>Container</key>
                    <string>List</string>
                    <key>Types</key>
                    <array>
                        <string>com.apple.cocoa.string</string>
                    </array>
                </dict>
                <key>ActionBundlePath</key>
                <string>/System/Library/Automator/Run Shell Script.action</string>
                <key>ActionName</key>
                <string>Run Shell Script</string>
                <key>ActionParameters</key>
                <dict>
                    <key>COMMAND_STRING</key>
                    <string>${cmd}</string>
                    <key>CheckedForUserDefaultShell</key>
                    <true/>
                    <key>inputMethod</key>
                    <integer>1</integer>
                    <key>shell</key>
                    <string>/bin/zsh</string>
                    <key>source</key>
                    <string></string>
                </dict>
                <key>BundleIdentifier</key>
                <string>com.apple.RunShellScript</string>
                <key>CFBundleVersion</key>
                <string>2.0.3</string>
                <key>CanShowSelectedItemsWhenRun</key>
                <false/>
                <key>CanShowWhenRun</key>
                <false/>
                <key>Category</key>
                <array>
                    <string>AMCategoryUtilities</string>
                </array>
                <key>Class Name</key>
                <string>RunShellScriptAction</string>
                <key>InputUUID</key>
                <string>A1B2C3D4-0001-4000-8000-000000000001</string>
                <key>Keywords</key>
                <array>
                    <string>Shell</string>
                    <string>Script</string>
                </array>
                <key>OutputUUID</key>
                <string>A1B2C3D4-0002-4000-8000-000000000002</string>
                <key>UUID</key>
                <string>A1B2C3D4-0003-4000-8000-000000000003</string>
                <key>UnlocalizedApplications</key>
                <array>
                    <string>Automator</string>
                </array>
            </dict>
        </dict>
    </array>
    <key>connectors</key>
    <dict/>
    <key>workflowMetaData</key>
    <dict>
        <key>serviceApplicationBundleID</key>
        <string>com.apple.finder</string>
        <key>serviceApplicationPath</key>
        <string>/System/Library/CoreServices/Finder.app</string>
        <key>serviceInputTypeIdentifier</key>
        <string>com.apple.FinderSync.file</string>
        <key>serviceOutputTypeIdentifier</key>
        <string>com.apple.Automator.nothing</string>
        <key>serviceProcessesInput</key>
        <integer>0</integer>
        <key>workflowTypeIdentifier</key>
        <string>com.apple.Automator.servicesMenu</string>
    </dict>
</dict>
</plist>
WFLOW
}

install_quick_action "折匣 - 直接解压" "\"${INSTALLED_CLI}\" extract --mode subfolder --notify \"\$@\""
install_quick_action "折匣 - 压缩为 ZIP" "\"${INSTALLED_CLI}\" compress --format zip --notify \"\$@\""
install_quick_action "折匣 - 极速压缩为 ORI" "\"${INSTALLED_CLI}\" compress --format ori --notify \"\$@\""

LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [[ -x "$LSREGISTER" ]]; then
  "$LSREGISTER" -u "$APP_BUNDLE" 2>/dev/null || true
  "$LSREGISTER" -f "$INSTALL_TARGET" || true
fi

pluginkit -a "$INSTALL_TARGET/Contents/PlugIns/OripackFinderSync.appex" || true
pluginkit -e use -i "com.oripack.app.FinderSync" || true
/System/Library/CoreServices/pbs -flush 2>/dev/null || true

echo "Done! Oripack v${MARKETING_VERSION} (build ${BUILD_NUMBER}) installed and FinderSync registered."
