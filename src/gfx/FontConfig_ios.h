#pragma once
// iPadOS: points fontconfig at the configuration the app ships (docs/ipad/PLAN.md P4.1). Fontconfig has no system
// configuration on iOS; assets/ios/fonts.conf names the system font folders and the generic families. Call before the
// first fontconfig call (Fonts::init does). Any thread.
namespace st::gfx {

// Sets FONTCONFIG_FILE unless it is set already (tests): fonts.conf in the app bundle's folder, else beside the executable.
void prepareFontconfigIos();

} // namespace st::gfx
