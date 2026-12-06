#pragma once
// iPadOS: where libcurl finds the CA certificates (docs/ipad/PLAN.md P3.4). The iOS build of libcurl / OpenSSL has no
// system CA path, so the app ships Mozilla's bundle (assets/ios/cacert.pem, copied to the app bundle's root by
// packaging/ios/make-ipa.sh). Any thread.
#include <string>

namespace st::http {

// The first existing of: $SHADETUBE_CA_BUNDLE (tests, command-line programs), cacert.pem in the app bundle's resource
// folder, cacert.pem beside the executable. "" when there is none (a warning is logged once; HTTPS then fails to verify).
const std::string& caBundlePath();

} // namespace st::http
