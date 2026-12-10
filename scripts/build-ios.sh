#!/bin/zsh
set -euo pipefail

# Direct arm64 clang build for xsComic on iOS / iPadOS 17.0+ (zero Xcode project).
#
# Usage:
#   ./scripts/build-ios.sh --sim          # build arm64 iOS Simulator .app
#   ./scripts/build-ios.sh --sim --run    # build, install, and launch in booted Simulator
#   ./scripts/build-ios.sh --device       # build arm64 iPhoneOS .app and .ipa
#
# Environment flags:
#   CBR_IOS_SIGN_IDENTITY=...   Codesigning identity for --device (default: "-" ad-hoc)
#   CBR_PROVISIONING_PROFILE=.. Path to .mobileprovision embedded for --device builds
#   CBR_BUNDLE_ID=...           Bundle identifier (default: com.xscomic.ios)
#   CBR_BUILD_NUMBER=...        CFBundleVersion (default: 1)

ROOT=${0:A:h:h}
cd "$ROOT"

TARGET_MODE=""
RUN_SIM=false
for arg in "$@"; do
    case "$arg" in
        --sim)    TARGET_MODE="sim" ;;
        --device) TARGET_MODE="device" ;;
        --run)    RUN_SIM=true ;;
        *)
            echo "usage: $0 (--sim [--run] | --device)" >&2
            exit 2
            ;;
    esac
done

if [[ -z "$TARGET_MODE" ]]; then
    echo "usage: $0 (--sim [--run] | --device)" >&2
    exit 2
fi

VERSION=$(<"$ROOT/VERSION")
BUILD_NUMBER=${CBR_BUILD_NUMBER:-1}
BUNDLE_ID=${CBR_BUNDLE_ID:-com.xscomic.ios}
SIGN_IDENTITY=${CBR_IOS_SIGN_IDENTITY:--}
PROVISIONING_PROFILE=${CBR_PROVISIONING_PROFILE:-}

SHARED_DIR="$ROOT/Sources/xsComic"
IOS_DIR="$ROOT/Sources/xsComicIOS"
SOURCES=(
    "$SHARED_DIR/XSCArchive.m"
    "$SHARED_DIR/XSCImageStore.m"
    "$SHARED_DIR/XSCReaderModel.m"
    "$SHARED_DIR/XSCMetalRenderer.m"
    "$IOS_DIR/XSCLibrary.m"
    "$IOS_DIR/XSCLibraryViewController.m"
    "$IOS_DIR/XSCMetalCanvasIOS.m"
    "$IOS_DIR/XSCReaderViewController.m"
    "$IOS_DIR/main_ios.m"
)

if [[ "$TARGET_MODE" == "sim" ]]; then
    SDK_NAME="iphonesimulator"
    TARGET_TRIPLE="arm64-apple-ios17.0-simulator"
    OUT_DIR="$ROOT/build/ios-sim"
    OPT_FLAGS=(-O2)
else
    SDK_NAME="iphoneos"
    TARGET_TRIPLE="arm64-apple-ios17.0"
    OUT_DIR="$ROOT/build/ios-device"
    OPT_FLAGS=(-Oz -flto -fvisibility=hidden -fno-exceptions -fno-objc-exceptions)
fi

SDK_PATH=$(xcrun --sdk "$SDK_NAME" --show-sdk-path)
mkdir -p "$OUT_DIR"
APP="$OUT_DIR/xsComic.app"
rm -rf "$APP"
mkdir -p "$APP"

CLANG_FLAGS=(
    -target "$TARGET_TRIPLE"
    -isysroot "$SDK_PATH"
    -fobjc-arc
    -Wall -Wextra
    -I"$SHARED_DIR"
    -I"$IOS_DIR"
    "${OPT_FLAGS[@]}"
)

LINK_FLAGS=(
    -framework UIKit
    -framework Foundation
    -framework CoreGraphics
    -framework ImageIO
    -framework IOSurface
    -framework Metal
    -framework QuartzCore
    -framework Accelerate
    -framework UniformTypeIdentifiers
    -lcompression
    -lz
    -lbz2
    -Wl,-dead_strip
    -Wl,-dead_strip_dylibs
    -Wl,-objc_stubs_small
    -Wl,-reproducible
)

# Build and cache App Store-safe vendored libarchive (BSD-2-Clause: RAR4/RAR5/7z/tar/zip)
# + decoder-only liblzma (0BSD) so iOS never links private /usr/lib/libarchive.2.dylib.
VENDOR_DIR="$ROOT/Vendor"
VENDOR_OUT="$OUT_DIR/vendor"
VENDOR_LIB="$VENDOR_OUT/libxsc_archive.a"
NEEDS_VENDOR_BUILD=false
if [[ ! -f "$VENDOR_LIB" ]]; then
    NEEDS_VENDOR_BUILD=true
elif [[ -n "$(find "$VENDOR_DIR" -type f -newer "$VENDOR_LIB" -print -quit 2>/dev/null)" ]]; then
    NEEDS_VENDOR_BUILD=true
fi

if $NEEDS_VENDOR_BUILD; then
    rm -rf "$VENDOR_OUT"
    mkdir -p "$VENDOR_OUT"
    VENDOR_COMMON=(-target "$TARGET_TRIPLE" -isysroot "$SDK_PATH" -fvisibility=hidden -DHAVE_CONFIG_H -w "${OPT_FLAGS[@]}")
    LZMA_INC=(-I"$VENDOR_DIR/liblzma" -I"$VENDOR_DIR/liblzma/api" -I"$VENDOR_DIR/liblzma/tuklib" -I"$VENDOR_DIR/liblzma/common" -I"$VENDOR_DIR/liblzma/check" -I"$VENDOR_DIR/liblzma/lz" -I"$VENDOR_DIR/liblzma/rangecoder" -I"$VENDOR_DIR/liblzma/lzma" -I"$VENDOR_DIR/liblzma/delta" -I"$VENDOR_DIR/liblzma/simple")
    LA_INC=(-DLIBARCHIVE_STATIC -DLZMA_API_STATIC -I"$VENDOR_DIR/libarchive" -I"$VENDOR_DIR/liblzma/api")

    for f in "$VENDOR_DIR"/liblzma/**/*.c(N); do
        xcrun clang "${VENDOR_COMMON[@]}" "${LZMA_INC[@]}" -c "$f" -o "$VENDOR_OUT/lzma_${f:t:r}.o" &
    done
    wait
    for f in "$VENDOR_DIR"/libarchive/*.c(N); do
        xcrun clang "${VENDOR_COMMON[@]}" "${LA_INC[@]}" -c "$f" -o "$VENDOR_OUT/la_${f:t:r}.o" &
    done
    wait
    xcrun ar rcs "$VENDOR_LIB" "$VENDOR_OUT"/*.o
fi

CLANG_FLAGS+=(-DXSC_ENABLE_LIBARCHIVE=1 -DXSC_VENDORED_LIBARCHIVE=1)
LINK_FLAGS+=("$VENDOR_LIB")

EXECUTABLE="$APP/xsComic"
xcrun clang "${CLANG_FLAGS[@]}" "${SOURCES[@]}" "${LINK_FLAGS[@]}" -o "$EXECUTABLE"

if [[ "$TARGET_MODE" == "device" ]]; then
    cp "$EXECUTABLE" "$OUT_DIR/xsComic-ios.symbols"
    xcrun strip -S -x -N "$EXECUTABLE"
    xcrun dyld_info -validate_only "$EXECUTABLE"
fi

# Compile iOS AppIcon (explicit iphone + ipad + ios-marketing 1024x1024 opaque RGB -> Assets.car + AppIcon*.png)
# Including ios-marketing guarantees App Store Connect / TestFlight extracts the 1024x1024 store icon.
ICON_CACHE="$OUT_DIR/icon-cache"
ICON_SRC="$ROOT/Assets/Brand/xsComic-app-mark.png"
if [[ ! -f "$ICON_CACHE/Assets.car" || "$ICON_SRC" -nt "$ICON_CACHE/Assets.car" || "$0" -nt "$ICON_CACHE/Assets.car" ]]; then
    rm -rf "$ICON_CACHE"
    ICON_STAGE=$(mktemp -d "/tmp/xscomic-ios-icon.XXXXXX")
    mkdir -p "$ICON_STAGE/AppIcon.xcassets/AppIcon.appiconset" "$ICON_CACHE"
    python3 - "$ICON_SRC" "$ICON_STAGE/AppIcon.xcassets/AppIcon.appiconset" <<'PY'
import json, os, sys
from PIL import Image

src_path, dst_dir = sys.argv[1], sys.argv[2]
base = Image.open(src_path).convert("RGB")
if base.size != (1024, 1024):
    base = base.resize((1024, 1024), Image.LANCZOS)

specs = [
    ("iphone", "20x20", "2x", 40),
    ("iphone", "20x20", "3x", 60),
    ("iphone", "29x29", "2x", 58),
    ("iphone", "29x29", "3x", 87),
    ("iphone", "40x40", "2x", 80),
    ("iphone", "40x40", "3x", 120),
    ("iphone", "60x60", "2x", 120),
    ("iphone", "60x60", "3x", 180),
    ("ipad", "20x20", "1x", 20),
    ("ipad", "20x20", "2x", 40),
    ("ipad", "29x29", "1x", 29),
    ("ipad", "29x29", "2x", 58),
    ("ipad", "40x40", "1x", 40),
    ("ipad", "40x40", "2x", 80),
    ("ipad", "76x76", "1x", 76),
    ("ipad", "76x76", "2x", 152),
    ("ipad", "83.5x83.5", "2x", 167),
    ("ios-marketing", "1024x1024", "1x", 1024),
]

written = {}
images = []
for idiom, size_str, scale, px in specs:
    fname = f"AppIcon-{px}.png"
    if px not in written:
        im = base if px == 1024 else base.resize((px, px), Image.LANCZOS)
        im.save(os.path.join(dst_dir, fname), "PNG", optimize=True)
        written[px] = fname
    images.append({
        "filename": fname,
        "idiom": idiom,
        "scale": scale,
        "size": size_str,
    })

with open(os.path.join(dst_dir, "Contents.json"), "w") as f:
    json.dump({"images": images, "info": {"author": "xcode", "version": 1}}, f, indent=2)
PY
    cat > "$ICON_STAGE/AppIcon.xcassets/Contents.json" <<'JSON'
{"info":{"author":"xcode","version":1}}
JSON
    xcrun actool "$ICON_STAGE/AppIcon.xcassets" \
        --compile "$ICON_CACHE" \
        --platform "$SDK_NAME" \
        --target-device iphone \
        --target-device ipad \
        --minimum-deployment-target 17.0 \
        --optimization space \
        --app-icon AppIcon \
        --output-partial-info-plist "$ICON_CACHE/icon-partial.plist" \
        --warnings --notices >/dev/null
    rm -rf "$ICON_STAGE"
fi
cp "$ICON_CACHE/Assets.car" "$APP/Assets.car"
for icon_png in "$ICON_CACHE"/AppIcon*.png(N); do
    cp "$icon_png" "$APP/"
done

# App Store privacy manifest (required-reason APIs: NSUserDefaults CA92.1 + stat/fstat C617.1).
cat > "$APP/PrivacyInfo.xcprivacy" <<'PRIV'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>NSPrivacyTracking</key><false/>
    <key>NSPrivacyTrackingDomains</key><array/>
    <key>NSPrivacyCollectedDataTypes</key><array/>
    <key>NSPrivacyAccessedAPITypes</key>
    <array>
        <dict>
            <key>NSPrivacyAccessedAPIType</key><string>NSPrivacyAccessedAPICategoryUserDefaults</string>
            <key>NSPrivacyAccessedAPITypeReasons</key><array><string>CA92.1</string></array>
        </dict>
        <dict>
            <key>NSPrivacyAccessedAPIType</key><string>NSPrivacyAccessedAPICategoryFileTimestamp</string>
            <key>NSPrivacyAccessedAPITypeReasons</key><array><string>C617.1</string></array>
        </dict>
    </array>
</dict>
</plist>
PRIV
plutil -convert binary1 "$APP/PrivacyInfo.xcprivacy"

SDK_VERSION=$(xcrun --sdk "$SDK_NAME" --show-sdk-version)
SDK_BUILD=$(xcrun --sdk "$SDK_NAME" --show-sdk-build-version)
HOST_BUILD=$(sw_vers -buildVersion)
XCODE_VER_RAW=$(xcodebuild -version | awk '/Xcode /{print $2}')
XCODE_BUILD=$(xcodebuild -version | awk '/Build version /{print $3}')
XCODE_MAJOR=${XCODE_VER_RAW%%.*}
XCODE_MINOR=${${XCODE_VER_RAW#*.}%%.*}
XCODE_NUM=$(printf "%02d%d0" "$XCODE_MAJOR" "$XCODE_MINOR")
if [[ "$TARGET_MODE" == "sim" ]]; then
    SUPPORTED_PLATFORM="iPhoneSimulator"
else
    SUPPORTED_PLATFORM="iPhoneOS"
fi

if [[ -n "$PROVISIONING_PROFILE" && -f "$PROVISIONING_PROFILE" ]]; then
    cp "$PROVISIONING_PROFILE" "$APP/embedded.mobileprovision"
fi

EXTRA_COMIC_UTIS="
                <string>com.xscomic.cbr</string>
                <string>com.xscomic.cb7</string>"
EXTRA_ARCHIVE_UTIS="
                <string>com.rarlab.rar-archive</string>
                <string>org.7-zip.7-zip-archive</string>"
EXTRA_IMPORTED_UTIS='
        <dict>
            <key>UTTypeIdentifier</key><string>com.xscomic.cbr</string>
            <key>UTTypeDescription</key><string>Comic Book RAR Archive</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.archive</string>
                <string>public.data</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array><string>cbr</string></array>
                <key>public.mime-type</key>
                <array><string>application/vnd.comicbook-rar</string></array>
            </dict>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key><string>com.xscomic.cb7</string>
            <key>UTTypeDescription</key><string>Comic Book 7-Zip Archive</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.archive</string>
                <string>public.data</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array><string>cb7</string></array>
                <key>public.mime-type</key>
                <array><string>application/x-cb7</string></array>
            </dict>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key><string>com.rarlab.rar-archive</string>
            <key>UTTypeDescription</key><string>RAR Archive</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.archive</string>
                <string>public.data</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array><string>rar</string></array>
                <key>public.mime-type</key>
                <array><string>application/vnd.rar</string></array>
            </dict>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key><string>org.7-zip.7-zip-archive</string>
            <key>UTTypeDescription</key><string>7-Zip Archive</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.archive</string>
                <string>public.data</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array><string>7z</string></array>
                <key>public.mime-type</key>
                <array><string>application/x-7z-compressed</string></array>
            </dict>
        </dict>'

cat > "$APP/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleDisplayName</key><string>xsComic</string>
    <key>CFBundleExecutable</key><string>xsComic</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleIcons</key>
    <dict>
        <key>CFBundlePrimaryIcon</key>
        <dict>
            <key>CFBundleIconFiles</key><array><string>AppIcon60x60</string></array>
            <key>CFBundleIconName</key><string>AppIcon</string>
        </dict>
    </dict>
    <key>CFBundleIcons~ipad</key>
    <dict>
        <key>CFBundlePrimaryIcon</key>
        <dict>
            <key>CFBundleIconFiles</key><array><string>AppIcon60x60</string><string>AppIcon76x76</string></array>
            <key>CFBundleIconName</key><string>AppIcon</string>
        </dict>
    </dict>
    <key>CFBundleName</key><string>xsComic</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleSupportedPlatforms</key><array><string>$SUPPORTED_PLATFORM</string></array>
    <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
    <key>BuildMachineOSBuild</key><string>$HOST_BUILD</string>
    <key>DTCompiler</key><string>com.apple.compilers.llvm.clang.1_0</string>
    <key>DTPlatformBuild</key><string>$SDK_BUILD</string>
    <key>DTPlatformName</key><string>$SDK_NAME</string>
    <key>DTPlatformVersion</key><string>$SDK_VERSION</string>
    <key>DTSDKBuild</key><string>$SDK_BUILD</string>
    <key>DTSDKName</key><string>${SDK_NAME}${SDK_VERSION}</string>
    <key>DTXcode</key><string>$XCODE_NUM</string>
    <key>DTXcodeBuild</key><string>$XCODE_BUILD</string>
    <key>CADisableMinimumFrameDurationOnPhone</key><true/>
    <key>ITSAppUsesNonExemptEncryption</key><false/>
    <key>LSRequiresIPhoneOS</key><true/>
    <key>MinimumOSVersion</key><string>17.0</string>
    <key>UIDeviceFamily</key>
    <array><integer>1</integer><integer>2</integer></array>
    <key>UIRequiredDeviceCapabilities</key>
    <array><string>arm64</string><string>metal</string></array>
    <key>UILaunchScreen</key><dict/>
    <key>UIRequiresFullScreen</key><false/>
    <key>LSSupportsOpeningDocumentsInPlace</key><true/>
    <key>UIFileSharingEnabled</key><true/>
    <key>NSPhotoLibraryAddUsageDescription</key><string>Save shared comic pages to your Photos library.</string>
    <key>UIApplicationSceneManifest</key>
    <dict>
        <key>UIApplicationSupportsMultipleScenes</key><false/>
        <key>UISceneConfigurations</key>
        <dict>
            <key>UIWindowSceneSessionRoleApplication</key>
            <array>
                <dict>
                    <key>UISceneConfigurationName</key><string>Default</string>
                    <key>UISceneDelegateClassName</key><string>XSCSceneDelegate</string>
                </dict>
            </array>
        </dict>
    </dict>
    <key>UISupportedInterfaceOrientations</key>
    <array>
        <string>UIInterfaceOrientationPortrait</string>
        <string>UIInterfaceOrientationLandscapeLeft</string>
        <string>UIInterfaceOrientationLandscapeRight</string>
    </array>
    <key>UISupportedInterfaceOrientations~ipad</key>
    <array>
        <string>UIInterfaceOrientationPortrait</string>
        <string>UIInterfaceOrientationPortraitUpsideDown</string>
        <string>UIInterfaceOrientationLandscapeLeft</string>
        <string>UIInterfaceOrientationLandscapeRight</string>
    </array>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key><string>Comic Book Archive</string>
            <key>CFBundleTypeRole</key><string>Viewer</string>
            <key>LSHandlerRank</key><string>Default</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>com.xscomic.cbz</string>
                <string>com.xscomic.cbt</string>$EXTRA_COMIC_UTIS
            </array>
        </dict>
        <dict>
            <key>CFBundleTypeName</key><string>Archive or Image Folder</string>
            <key>CFBundleTypeRole</key><string>Viewer</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>public.zip-archive</string>
                <string>public.tar-archive</string>
                <string>public.archive</string>
                <string>public.folder</string>$EXTRA_ARCHIVE_UTIS
            </array>
        </dict>
    </array>
    <key>UTImportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key><string>com.xscomic.cbz</string>
            <key>UTTypeDescription</key><string>Comic Book ZIP Archive</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.zip-archive</string>
                <string>public.archive</string>
                <string>public.data</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array><string>cbz</string></array>
                <key>public.mime-type</key>
                <array><string>application/vnd.comicbook+zip</string></array>
            </dict>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key><string>com.xscomic.cbt</string>
            <key>UTTypeDescription</key><string>Comic Book TAR Archive</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.tar-archive</string>
                <string>public.archive</string>
                <string>public.data</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array><string>cbt</string></array>
                <key>public.mime-type</key>
                <array><string>application/x-cbt</string></array>
            </dict>
        </dict>$EXTRA_IMPORTED_UTIS
    </array>
</dict>
</plist>
PLIST

plutil -lint -s "$APP/Info.plist"
plutil -convert binary1 "$APP/Info.plist"
chmod 755 "$APP" "$EXECUTABLE"

if [[ "$SIGN_IDENTITY" == "-" ]]; then
    codesign --force --sign - "$APP"
elif [[ -n "$PROVISIONING_PROFILE" && -f "$PROVISIONING_PROFILE" ]]; then
    ENTITLEMENTS_TMP=$(mktemp "/tmp/xscomic-ios-entitlements.XXXXXX.plist")
    PROFILE_PLIST=$(mktemp "/tmp/xscomic-ios-profile.XXXXXX.plist")
    security cms -D -i "$PROVISIONING_PROFILE" > "$PROFILE_PLIST" 2>/dev/null
    TEAM_ID=$(/usr/libexec/PlistBuddy -c "Print :TeamIdentifier:0" "$PROFILE_PLIST")
    APP_ID_PREFIX=$(/usr/libexec/PlistBuddy -c "Print :ApplicationIdentifierPrefix:0" "$PROFILE_PLIST")
    GET_TASK_ALLOW=$(/usr/libexec/PlistBuddy -c "Print :Entitlements:get-task-allow" "$PROFILE_PLIST" 2>/dev/null || echo "false")
    BETA_REPORTS=$(/usr/libexec/PlistBuddy -c "Print :Entitlements:beta-reports-active" "$PROFILE_PLIST" 2>/dev/null || echo "")
    BETA_XML=""
    if [[ "$BETA_REPORTS" == "true" ]]; then
        BETA_XML="
    <key>beta-reports-active</key><true/>"
    fi
    cat > "$ENTITLEMENTS_TMP" <<ENT
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>application-identifier</key><string>${APP_ID_PREFIX}.${BUNDLE_ID}</string>
    <key>com.apple.developer.team-identifier</key><string>${TEAM_ID}</string>
    <key>get-task-allow</key><${GET_TASK_ALLOW}/>${BETA_XML}
</dict>
</plist>
ENT
    codesign --force --timestamp --entitlements "$ENTITLEMENTS_TMP" --sign "$SIGN_IDENTITY" "$APP"
    rm -f "$ENTITLEMENTS_TMP" "$PROFILE_PLIST"
else
    codesign --force --timestamp --sign "$SIGN_IDENTITY" "$APP"
fi

if [[ "$TARGET_MODE" == "device" ]]; then
    IPA="$OUT_DIR/xsComic-$VERSION-ios.ipa"
    IPA_STAGE=$(mktemp -d "/tmp/xscomic-ipa.XXXXXX")
    trap 'rm -rf "$IPA_STAGE"' EXIT
    mkdir -p "$IPA_STAGE/Payload"
    /usr/bin/ditto "$APP" "$IPA_STAGE/Payload/xsComic.app"
    rm -f "$IPA"
    (cd "$IPA_STAGE" && /usr/bin/zip -9 -y -r -q "$IPA" Payload)
    echo "$IPA"
fi

echo "$APP"

if [[ "$TARGET_MODE" == "sim" && "$RUN_SIM" == true ]]; then
    xcrun simctl install booted "$APP"
    xcrun simctl launch booted "$BUNDLE_ID"
fi
