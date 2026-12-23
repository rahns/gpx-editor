# Builds the Live Activity's extension by hand, as Foundry's builder makes only the app:
# build/appex/ReelWidgets.appex, which henge-project.json copies into the app as PlugIns/ReelWidgets.appex.
# Runs from the project folder before each Foundry build.
F=/henge/toolchain
MIN=18.0
# An extension's version has to equal its app's, and its bundle ID has to start with the app's.
VERSION=$(sed -n 's/^ *"version": *"\([^"]*\)".*/\1/p' henge-project.json)
BUNDLE=$(sed -n 's/^ *"bundle_id": *"\([^"]*\)".*/\1/p' henge-project.json)
OUT=build/appex/ReelWidgets.appex
mkdir -p $OUT build/obj

files="$(find Widgets Shared -name '*.swift' | sort)"
stamp=$( (cat $files foundry/widgets.sh; echo $VERSION $BUNDLE) | md5sum | cut -c1-32)
if [ -f $OUT/ReelWidgets ] && [ "$(cat build/obj/ReelWidgets.stamp 2>/dev/null)" = "$stamp" ]; then
  echo "ReelWidgets: up to date"; exit 0
fi
echo "ReelWidgets: compiling"
swift-frontend -frontend -c $files -module-name ReelWidgets -parse-as-library -application-extension \
  -target arm64-apple-ios$MIN -sdk $F/sdk/iPhoneOS.sdk -swift-version 5 \
  -resource-dir $F/lib/swift -enable-objc-interop -no-color-diagnostics \
  -module-cache-path $F/module-cache -O \
  -in-process-plugin-server-path $F/lib/swift/host/libSwiftInProcPluginServer.dylib -plugin-path $F/lib/swift/host/plugins \
  -o build/obj/ReelWidgets.swift.o || exit 1

echo "ReelWidgets: linking"
RT=$F/lib/clang/$(ls $HENGE_TOOLS/lib/clang | tail -1)/lib/darwin/libclang_rt.ios.a
ld -syslibroot $F/sdk/iPhoneOS.sdk -arch arm64 -platform_version ios $MIN 27.0 -e _NSExtensionMain -dead_strip -application_extension -adhoc_codesign \
  -L$F/sdk/iPhoneOS.sdk/usr/lib/swift -L$F/lib/swift/iphoneos -rpath /usr/lib/swift -rpath @executable_path/../../Frameworks \
  -o $OUT/ReelWidgets build/obj/ReelWidgets.swift.o \
  -framework Foundation -framework UIKit -framework SwiftUI -framework WidgetKit -framework ActivityKit \
  -lobjc -lSystem $RT || exit 1

cat > $OUT/Info.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key><string>en</string>
	<key>CFBundleDisplayName</key><string>GPX to Reel</string>
	<key>CFBundleExecutable</key><string>ReelWidgets</string>
	<key>CFBundleIdentifier</key><string>$BUNDLE.widgets</string>
	<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
	<key>CFBundleName</key><string>ReelWidgets</string>
	<key>CFBundlePackageType</key><string>XPC!</string>
	<key>CFBundleShortVersionString</key><string>$VERSION</string>
	<key>CFBundleVersion</key><string>$VERSION</string>
	<key>CFBundleSupportedPlatforms</key><array><string>iPhoneOS</string></array>
	<key>MinimumOSVersion</key><string>$MIN</string>
	<key>UIDeviceFamily</key><array><integer>1</integer></array>
	<key>UIRequiredDeviceCapabilities</key><array><string>arm64</string></array>
	<key>NSExtension</key>
	<dict>
		<key>NSExtensionPointIdentifier</key><string>com.apple.widgetkit-extension</string>
	</dict>
</dict>
</plist>
PLIST
echo "$stamp" > build/obj/ReelWidgets.stamp
