#pragma once
// Hands things to the desktop: a web page or another URI to the default browser / handler, a file to its default app,
// a folder to the file manager, a file shown selected in its folder.
//   Windows (SystemOpen.cpp): ShellExecuteW / explorer.exe, as the pages always did.
//   Linux (SystemOpen_linux.cpp): GtkUriLauncher / GtkFileLauncher (GTK 4.10+; through the OpenURI portal in a
//   Flatpak), g_app_info_launch_default_for_uri when there is no display yet.
// UI thread. Never throws; failures are logged.
#include <string>
#include <string_view>

namespace st::app::sysopen {

void url(std::wstring_view uri);          // https://..., mailto:, ms-settings:... (Windows) / settings URIs (Linux)
void url(std::string_view uri);
void path(std::wstring_view file);        // a file with its default app, or a folder in the file manager (a URL: as url())
void folder(std::wstring_view dir);       // a folder in the file manager
void reveal(std::wstring_view file);      // the file's folder with the file selected

#if defined(ST_IOS) && ST_IOS
// iPadOS only (SystemOpen_ios.mm, P10.1). There is no save dialog there (ui/FileDialog: a save goes to
// Documents/Exports), so a file the app just wrote goes on through the share sheet: Save to Files, AirDrop, Photos,
// Messages, other apps.
void share(std::wstring_view file);
// The "saved" toast for such a file: the share sheet opens at once and the toast's action ("Paylaş") opens it again.
// The desktop's toasts offer "Dosyayı göster" (reveal()) instead.
void savedFile(const std::wstring& message, std::wstring_view file);
// The Files app can show this file's folder (it is inside the app's Documents): "show in folder" items are hidden
// when not, rather than falling back to the share sheet under a folder label.
bool canReveal(std::wstring_view file);
#endif

} // namespace st::app::sysopen
