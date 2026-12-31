// LCAppUpdates entry point.
//
// LiveContainer UIAddOn only: place LCAppUpdates.dylib in
// Documents/Tweaks/UIAddOns of a LiveContainer build with the
// Add-on system. The constructor registers an "Updates" tab
// through the host's runtime LCUITweakHelper class. Any other
// placement does nothing.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#include <dlfcn.h>

extern UIViewController *LCAppUpdatesTabViewController(void);
extern void LCAppUpdatesStart(void);

@interface LCUITweakHelper : NSObject
+ (void)registerTabBarItem:(UIViewController * (^)(void))vcBuilder
                       tag:(NSString *)tag
                tabBarText:(NSString *)tabBarText
         tabBarSystemImage:(NSString *)tabBarSystemImage;
@end

static BOOL LCAppUpdatesIsPrimaryLiveContainer(void) {
    NSArray *urlTypes = NSBundle.mainBundle.infoDictionary[@"CFBundleURLTypes"];
    for (NSDictionary *urlType in urlTypes) {
        for (NSString *scheme in urlType[@"CFBundleURLSchemes"]) {
            if ([scheme isEqualToString:@"livecontainer"]) return YES;
        }
    }
    return NO;
}

__attribute__((constructor))
static void LCAppUpdatesConstructor(void) {
    Dl_info info;
    if (!dladdr((const void *)&LCAppUpdatesConstructor, &info) || !info.dli_fname) return;
    NSString *parent = [@(info.dli_fname).stringByDeletingLastPathComponent lastPathComponent];
    if (![parent isEqualToString:@"UIAddOns"]) return;
    Class helper = NSClassFromString(@"LCUITweakHelper");
    if (!helper || !LCAppUpdatesIsPrimaryLiveContainer()) return;
    NSString *language = NSLocale.preferredLanguages.firstObject ?: @"";
    [helper registerTabBarItem:^UIViewController *{
        return LCAppUpdatesTabViewController();
    } tag:@"lcappupdates"
     tabBarText:[language hasPrefix:@"zh"] ? @"更新" : @"Updates"
     tabBarSystemImage:@"arrow.triangle.2.circlepath"];
    // Start checking now so the badge is set before the tab is opened.
    dispatch_async(dispatch_get_main_queue(), ^{
        LCAppUpdatesStart();
    });
}

const char *LCAppUpdatesOwnPath(void) {
    Dl_info info;
    if (dladdr((const void *)&LCAppUpdatesOwnPath, &info) && info.dli_fname) {
        return info.dli_fname;
    }
    return NULL;
}
