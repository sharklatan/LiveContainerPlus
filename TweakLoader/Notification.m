//
//  Notification.m
//  LiveContainer
//
//  Created by s s on 2025/7/21.
//

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "UserNotifications/UserNotifications.h"
#import "../LiveContainer/utils.h"
@interface UNUserNotificationCenter(private)
@property (nonatomic, copy) NSString *bundleIdentifier;
@end

// Per-guest-app badge attribution: LiveContainer's icon shows the total,
// but each guest only reports its own number. Record each guest's badge
// in the shared defaults (keyed by its data container UUID) so the app
// list can show which app the notifications belong to, and keep the
// system badge set to the sum across guests.
static NSString * const LCBadgeStoreKey = @"LCPerAppBadges";
static IMP origSetBadgeImp = NULL;
static IMP origAddRequestImp = NULL;

static NSString *LCBadgeGuestKey(void) {
    NSString *key = NSUserDefaults.guestAppInfo[@"LCDataUUID"];
    if (!key.length) key = NSUserDefaults.lcGuestAppId;
    return key.length ? key : nil;
}

static NSInteger LCBadgeRecord(NSString *key, NSInteger value) {
    if (!key) return value;
    NSUserDefaults *defaults = NSUserDefaults.lcSharedDefaults;
    if (!defaults) return value;
    NSMutableDictionary *store = [NSMutableDictionary dictionaryWithDictionary:[defaults objectForKey:LCBadgeStoreKey] ?: @{}];
    if (value > 0) store[key] = @(value); else [store removeObjectForKey:key];
    [defaults setObject:store forKey:LCBadgeStoreKey];
    NSInteger total = 0;
    for (NSNumber *n in store.allValues) total += n.integerValue;
    return total;
}

static void LCSetBadgeHook(id self, SEL cmd, NSInteger badge) {
    NSInteger total = LCBadgeRecord(LCBadgeGuestKey(), badge);
    if (origSetBadgeImp) ((void (*)(id, SEL, NSInteger))origSetBadgeImp)(self, cmd, total);
}

static void LCAddRequestHook(id self, SEL cmd, UNNotificationRequest *request, void (^handler)(NSError *)) {
    NSNumber *badge = request.content.badge;
    if (badge) {
        NSInteger total = LCBadgeRecord(LCBadgeGuestKey(), badge.integerValue);
        UIApplication *app = [UIApplication sharedApplication];
        if (app && origSetBadgeImp) {
            ((void (*)(id, SEL, NSInteger))origSetBadgeImp)(app, @selector(setApplicationIconBadgeNumber:), total);
        }
    }
    if (origAddRequestImp) ((void (*)(id, SEL, id, id))origAddRequestImp)(self, cmd, request, handler);
}

static void LCInstallBadgeHooks(void) {
    Method setBadge = class_getInstanceMethod([UIApplication class], @selector(setApplicationIconBadgeNumber:));
    if (setBadge) origSetBadgeImp = method_setImplementation(setBadge, (IMP)LCSetBadgeHook);
    Method addRequest = class_getInstanceMethod([UNUserNotificationCenter class], NSSelectorFromString(@"addRequest:withCompletionHandler:"));
    if (addRequest) origAddRequestImp = method_setImplementation(addRequest, (IMP)LCAddRequestHook);
}

__attribute__((constructor))
static void UNHooksInit(void) {
    if(!NSUserDefaults.lcGuestAppId) return;
    LCInstallBadgeHooks();
    if([NSUserDefaults.guestAppInfo[@"fixLocalNotification"] boolValue] || NSUserDefaults.isSideStore) {
        [UNUserNotificationCenter.currentNotificationCenter setBundleIdentifier:[NSUserDefaults.lcMainBundle bundleIdentifier]];
    }
}
