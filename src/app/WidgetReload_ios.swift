// WidgetCenter is Swift only: the one call the app makes into it, as a C function for WidgetBridge_ios.mm (compiled apart
// by src/app/CMakeLists.txt and linked into Electra).
import WidgetKit

@_cdecl("st_widgets_reload")
public func st_widgets_reload() {
    WidgetCenter.shared.reloadAllTimelines()
}
