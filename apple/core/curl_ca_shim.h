// Forced into libchiaki's PSN sources on iOS/tvOS: curl handles go through the bridge, which
// points them at the app's CA bundle (curl over Mbed TLS has no access to Apple's trust store).
#pragma once
#include <curl/curl.h>
CURL *lp_curl_easy_init(void);
#define curl_easy_init lp_curl_easy_init
