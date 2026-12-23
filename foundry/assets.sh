# Compiles the icon and accent colour with carc (Foundry's Toolkit), as Xcode's actool isn't on the phone.
# Runs from the project folder before each Foundry build.
rm -rf build/assets && mkdir -p build/assets
carc compile App/Resources/Assets.xcassets build/assets --app-icon AppIcon --accent AccentColor --min-ios 18.0
