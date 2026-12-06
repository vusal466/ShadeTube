#pragma once
// iPadOS: the system proxy of the "Sistem" mode (docs/ipad/PLAN.md P3.4), from the Wi-Fi / VPN settings
// (CFNetworkCopySystemProxySettings). Used by Proxy_linux.cpp where GNOME's settings are read on Linux.
#include <string>

namespace st::proxy {

// A libcurl proxy URL ("http://host:port" for the HTTPS or HTTP proxy, else "socks5h://host:port"), or "" when no
// manual proxy is set (direct). An automatic configuration (PAC script) is not supported: logged once, treated as
// direct. Read at most every few seconds. Any thread.
std::string iosSystemProxy();

} // namespace st::proxy
