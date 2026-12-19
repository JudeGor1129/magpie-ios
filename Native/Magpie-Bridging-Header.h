#include "../CoreBridge/MagpieCore.h"
#import <WebKit/WebKit.h>

static inline void MagpieRunWebScript(WKWebView * _Nonnull view, NSString * _Nonnull source, NSDictionary<NSString *, id> * _Nonnull arguments, void (^ _Nonnull reply)(id _Nullable, NSError * _Nullable)) {
  [view callAsyncJavaScript:source arguments:arguments inFrame:nil inContentWorld:WKContentWorld.defaultClientWorld completionHandler:reply];
}
static inline void MagpieRefreshCatalog(WKWebView * _Nonnull view, NSString * _Nonnull source, NSDictionary<NSString *, id> * _Nonnull arguments, void (^ _Nonnull reply)(id _Nullable, NSError * _Nullable)) {
  [view callAsyncJavaScript:source arguments:arguments inFrame:nil inContentWorld:WKContentWorld.pageWorld completionHandler:reply];
}
