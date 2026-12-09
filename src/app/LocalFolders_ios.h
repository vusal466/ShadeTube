#pragma once
// iPadOS (P10.3, LocalFolders_ios.mm): the "Yerel dosyalar" folders at launch: paths from an older app container moved
// to the current one, the picked folders' security scopes reopened from their bookmarks, and the app's Documents folder
// listed on a profile's first launch. UI thread, once, before the local library and the downloads load.
#if defined(ST_IOS) && ST_IOS
namespace st::app::localfolders {

void prepare();

} // namespace st::app::localfolders
#endif
