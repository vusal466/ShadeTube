#pragma once
// The iPadOS sign-in sheet's test hooks (app/LoginWindow_ios.mm; tests/ios/login_app). The window itself is
// LoginWindow::open (LoginWindow.h). Main thread only.
#include <string>

namespace st::app::loginsheet {

bool isOpen();               // a sign-in sheet is presented (and not finished)
bool loading();              // its web view is loading
std::string pageTitle();     // the page's <title> ("" without a sheet)
void load(const std::string& url);   // navigates the sheet's web view (as if a link was followed)
void cancel();               // the Cancel button

} // namespace st::app::loginsheet
