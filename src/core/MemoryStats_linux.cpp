// Linux memory diagnostics from /proc/self (status, smaps_rollup, maps) and glibc's allocator (mallinfo2). The fields of
// Snapshot keep their Windows names; what they mean here:
//   privateCommit      anonymous memory, resident + swapped out (RssAnon + VmSwap): what the process really costs
//   workingSet         VmRSS (resident, private + shared)
//   privateWorkingSet  RssAnon (resident private): what a task manager's "Memory" column shows
//   committedPrivate   anonymous resident pages (smaps_rollup "Anonymous")
//   committedMapped    resident file-backed pages that are not the executable / libraries (RssFile + RssShmem - image)
//   committedImage     resident pages of the executable and shared libraries (r-x / r-- mappings of *.so and the exe)
//   heapCommitted      malloc's arenas and mmap'ed blocks; heapAllocated: the bytes in use
#include "core/MemoryStats.h"

#include <malloc.h>
#if defined(ST_IOS) && ST_IOS
#include <mach/mach.h>      // task_info, task_threads
#include <malloc/malloc.h>  // malloc_zone_statistics
#define ST_MEM_MACH 1       // iPadOS: no /proc; the Mach task's numbers
#endif

#include <algorithm>
#include <cctype>
#include <cstdio>
#include <format>
#include <fstream>
#include <map>
#include <sstream>
#include <string>
#include <vector>

namespace st::mem {

namespace {

double mb(uint64_t bytes) { return static_cast<double>(bytes) / (1024.0 * 1024.0); }

#ifndef ST_MEM_MACH
// "Key:   1234 kB" lines of a /proc file.
std::map<std::string, uint64_t> kbFields(const char* file) {
    std::map<std::string, uint64_t> out;
    std::ifstream in(file);
    std::string line;
    while (std::getline(in, line)) {
        const size_t colon = line.find(':');
        if (colon == std::string::npos) continue;
        std::istringstream v(line.substr(colon + 1));
        uint64_t n = 0;
        std::string unit;
        if (v >> n) {
            v >> unit;
            out[line.substr(0, colon)] = unit == "kB" ? n * 1024 : n;
        }
    }
    return out;
}

// Resident bytes of the executable's and the shared libraries' mappings (smaps: each mapping's Rss).
uint64_t imageResident() {
    std::ifstream in("/proc/self/smaps");
    std::string line;
    bool image = false;
    uint64_t total = 0;
    while (std::getline(in, line)) {
        if (!line.empty() && std::isxdigit(static_cast<unsigned char>(line[0])) && line.find('-') < 17) {
            // "start-end perms offset dev inode path"
            const size_t slash = line.find('/');
            const std::string path = slash == std::string::npos ? std::string() : line.substr(slash);
            image = !path.empty() && (path.find(".so") != std::string::npos || line.find(" r-xp ") != std::string::npos);
        } else if (image && line.starts_with("Rss:")) {
            std::istringstream v(line.substr(4));
            uint64_t kb = 0;
            v >> kb;
            total += kb * 1024;
        }
    }
    return total;
}
#endif

} // namespace

#ifdef ST_MEM_MACH
// iPadOS (docs/ipad/PLAN.md P3.5): what Xcode's memory gauge shows. phys_footprint = the dirty + compressed memory the
// system charges the app for (what jetsam judges); internal = resident private pages; external = resident file-backed.
Snapshot take() {
    Snapshot s;
    task_vm_info_data_t info{};
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, reinterpret_cast<task_info_t>(&info), &count) == KERN_SUCCESS) {
        s.privateCommit = info.phys_footprint;
        s.workingSet = info.resident_size;
        s.privateWorkingSet = info.internal;
        s.committedPrivate = info.internal + info.compressed;
        s.committedMapped = info.external;
    }
    malloc_statistics_t heap{};
    malloc_zone_statistics(nullptr, &heap);   // every zone
    s.heapCommitted = heap.size_allocated;
    s.heapAllocated = heap.size_in_use;
    return s;
}
#else
Snapshot take() {
    Snapshot s;
    auto status = kbFields("/proc/self/status");
    s.workingSet = status["VmRSS"];
    s.privateWorkingSet = status["RssAnon"];
    s.privateCommit = status["RssAnon"] + status["VmSwap"];
    auto rollup = kbFields("/proc/self/smaps_rollup");
    s.committedPrivate = rollup.count("Anonymous") ? rollup["Anonymous"] : status["RssAnon"];
    s.committedImage = imageResident();
    const uint64_t fileBacked = status["RssFile"] + status["RssShmem"];
    s.committedMapped = fileBacked > s.committedImage ? fileBacked - s.committedImage : 0;
#if defined(__GLIBC__) && (__GLIBC__ > 2 || (__GLIBC__ == 2 && __GLIBC_MINOR__ >= 33))
    const struct mallinfo2 mi = mallinfo2();
    s.heapCommitted = mi.arena + mi.hblkhd;
    s.heapAllocated = mi.uordblks + mi.hblkhd;
#endif
    return s;
}
#endif

std::string describe(const Snapshot& s) {
    return std::format("commit {:.1f} MB, private ws {:.1f} MB, ws {:.1f} MB | private {:.1f} MB (heap {:.1f}/{:.1f} MB), "
                       "mapped {:.1f} MB, image {:.1f} MB",
                       mb(s.privateCommit), mb(s.privateWorkingSet), mb(s.workingSet), mb(s.committedPrivate),
                       mb(s.heapAllocated), mb(s.heapCommitted), mb(s.committedMapped), mb(s.committedImage));
}

#ifdef ST_MEM_MACH
// No per-mapping breakdown on iOS (no /proc): the totals and the thread count.
std::string detailedReport() {
    std::string out = "memory: " + describe(take()) + "\n";
    thread_act_array_t threads = nullptr;
    mach_msg_type_number_t count = 0;
    if (task_threads(mach_task_self(), &threads, &count) == KERN_SUCCESS) {
        out += std::format("  Threads: {}\n", count);
        for (mach_msg_type_number_t i = 0; i < count; ++i) mach_port_deallocate(mach_task_self(), threads[i]);
        vm_deallocate(mach_task_self(), reinterpret_cast<vm_address_t>(threads), count * sizeof(thread_t));
    }
    return out;
}
#else
std::string detailedReport() {
    const Snapshot s = take();
    std::string out = "memory: " + describe(s) + "\n";
    // The largest mappings by resident size (anonymous ones are the heaps, stacks and driver allocations).
    struct Region {
        std::string name;
        uint64_t rss = 0;
    };
    std::vector<Region> regions;
    std::ifstream in("/proc/self/smaps");
    std::string line, current;
    while (std::getline(in, line)) {
        if (!line.empty() && std::isxdigit(static_cast<unsigned char>(line[0])) && line.find('-') < 17) {
            const size_t slash = line.find_first_of("/[");
            current = slash == std::string::npos ? "[anonymous]" : line.substr(slash);
        } else if (line.starts_with("Rss:")) {
            std::istringstream v(line.substr(4));
            uint64_t kb = 0;
            v >> kb;
            if (kb) regions.push_back({current, kb * 1024});
        }
    }
    std::map<std::string, uint64_t> byName;
    for (const auto& r : regions) byName[r.name] += r.rss;
    std::vector<std::pair<uint64_t, std::string>> sorted;
    for (const auto& [name, rss] : byName) sorted.emplace_back(rss, name);
    std::sort(sorted.rbegin(), sorted.rend());
    out += "largest mappings (resident):\n";
    for (size_t i = 0; i < sorted.size() && i < 25; ++i) out += std::format("  {:8.1f} MB  {}\n", mb(sorted[i].first), sorted[i].second);
    if (std::FILE* f = std::fopen("/proc/self/status", "r")) {
        char buf[256];
        while (std::fgets(buf, sizeof buf, f))
            if (std::string_view(buf).starts_with("Threads:")) out += std::string("  ") + buf;
        std::fclose(f);
    }
    return out;
}
#endif

} // namespace st::mem
