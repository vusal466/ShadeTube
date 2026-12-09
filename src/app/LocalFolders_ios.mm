// "Yerel dosyalar" on iPadOS (P10.3; LocalFolders_ios.h). Runs once at launch, before the local library and the
// downloads load:
//  - paths saved under an older app container (the system may move it on an update or reinstall) come back under the
//    current one (paths::rebaseContainer): the listed folders and a custom downloads folder;
//  - the folders picked in earlier launches get their security scope back (ui::filedialog::restoreFolderAccess, the
//    bookmarks FileDialog_uikit.mm saved); one that resolves somewhere else now is renamed in the list;
//  - the first launch of a profile lists the app's Documents folder (what the Files app shows as "On My iPad > Electra"),
//    so music copied there in Files shows up without a picker. A marker file in appData() records that it was done:
//    a user who removes Documents from the list later keeps it removed. LocalLibrary's walk leaves Documents/Downloads
//    (the app's own downloads) and Documents/Exports (share cards, exported lists) out.
#if defined(ST_IOS) && ST_IOS
#include "app/LocalFolders_ios.h"

#include "app/LocalLibrary.h"
#include "core/Log.h"
#include "core/Paths.h"
#include "core/Settings.h"
#include "core/Utf.h"

#include <algorithm>
#include <filesystem>
#include <fstream>
#include <optional>
#include <string>
#include <utility>
#include <vector>

namespace st::ui::filedialog {
// ui/FileDialog_uikit.mm: { the path saved with a folder bookmark, the path it resolves to now }.
std::vector<std::pair<std::filesystem::path, std::filesystem::path>> restoreFolderAccess();
}

namespace st::app::localfolders {

namespace {

// `p` with its leading `from` (the folder itself or a path under it) replaced by `to`.
std::optional<std::string> moved(const std::string& p, const std::string& from, const std::string& to) {
    if (p == from) return to;
    if (p.size() > from.size() && p.compare(0, from.size(), from) == 0 && p[from.size()] == '/')
        return to + p.substr(from.size());
    return std::nullopt;
}

std::filesystem::path markerFile() { return paths::appData() / "ios-documents-listed"; }

} // namespace

void prepare() {
    auto& s = Settings::get();
    int rebased = 0, renamed = 0;
    for (auto& f : s.localFolders) {
        std::string r = paths::rebaseContainer(f);
        if (r != f) {
            ST_LOG_INFO("local", "folder moved with the app's container: {}", r);
            f = std::move(r);
            ++rebased;
        }
    }
    if (!s.downloadsDir.empty()) {
        std::string r = paths::rebaseContainer(s.downloadsDir);
        if (r != s.downloadsDir) {
            s.downloadsDir = std::move(r);
            ++rebased;
        }
    }

    const auto restored = ui::filedialog::restoreFolderAccess();
    for (const auto& [saved, now] : restored) {
        const std::string from = paths::rebaseContainer(saved.string()), to = now.string();
        if (from == to) continue;
        for (auto& f : s.localFolders)
            if (auto m = moved(f, from, to)) {
                f = std::move(*m);
                ++renamed;
            }
    }

    bool documentsListed = false;
    std::error_code ec;
    if (!std::filesystem::exists(markerFile(), ec)) {
        const std::wstring docs = local::normalizeFolder(toWide(paths::documentsDir().string()));
        if (!docs.empty()) {
            // Folders inside Documents are covered by it now.
            std::erase_if(s.localFolders, [&](const std::string& f) { return local::isUnder(toWide(f), docs); });
            s.localFolders.insert(s.localFolders.begin(), toUtf8(docs));
            documentsListed = true;
        }
        std::ofstream(markerFile()) << "1\n";
    }

    // Two entries that became one path (an old and a new container) are one folder.
    std::vector<std::string> unique;
    for (auto& f : s.localFolders)
        if (std::find(unique.begin(), unique.end(), f) == unique.end()) unique.push_back(std::move(f));
    const bool merged = unique.size() != s.localFolders.size();
    s.localFolders = std::move(unique);

    if (rebased || renamed || documentsListed || merged) s.markDirty();
    ST_LOG_INFO("local", "iPadOS folders: {} listed{}, {} from an older container, {} bookmarked folders reopened ({} renamed)",
                s.localFolders.size(), documentsListed ? " (Documents added)" : "", rebased, restored.size(), renamed);
}

} // namespace st::app::localfolders
#endif
