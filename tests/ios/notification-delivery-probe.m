// Compile the production options class and delegate methods against Apple's frameworks.
#import <Foundation/Foundation.h>
#import "APPNotificationOptions.h"
#import "UNNotificationRequest+APPLocalNotification.h"
#import "APPNotificationHttp.h"

NSString * const kAPPGeneralCategory = @"APP_GENERAL";

static void check(BOOL condition, NSString* message) {
    if (!condition) {
        NSLog(@"FAIL: %@", message);
        exit(1);
    }
}

@interface NotificationProbe : NSObject
@property UNNotificationRequest* request;
@end
@implementation NotificationProbe @end
@interface ResponseProbe : NSObject
@property NotificationProbe* notification;
@property NSString* actionIdentifier;
@end
@implementation ResponseProbe @end
@interface PushTriggerProbe : NSObject <NSCopying> @end
@implementation PushTriggerProbe
- (BOOL)isKindOfClass:(Class)type { return type == UNPushNotificationTrigger.class || [super isKindOfClass:type]; }
- (id)copyWithZone:(NSZone*)zone { return self; }
@end

@interface CenterProbe : NSObject
@property (weak) id<UNUserNotificationCenterDelegate> delegate;
@end
@implementation CenterProbe @end
@interface APPNotificationHttp (Probe)
- (void)installIn:(UNUserNotificationCenter*)center;
@end

@interface PreviousDelegate : NSObject <UNUserNotificationCenterDelegate>
@property NSUInteger presentations;
@property NSUInteger responses;
@end
@implementation PreviousDelegate
- (void)userNotificationCenter:(UNUserNotificationCenter*)center willPresentNotification:(UNNotification*)notification withCompletionHandler:(void (^)(UNNotificationPresentationOptions))completion {
    self.presentations++;
    completion(UNNotificationPresentationOptionNone);
}
- (void)userNotificationCenter:(UNUserNotificationCenter*)center didReceiveNotificationResponse:(UNNotificationResponse*)response withCompletionHandler:(void (^)(void))completion {
    self.responses++;
    completion();
}
@end

// Takes the place of the dialog, which needs UIKit. The user "taps" with answer.
typedef void (^APPNotificationPopupAnswer)(UNNotificationRequest* request, NSString* action, NSString* text);
@interface APPNotificationPopup : NSObject
@end
@implementation APPNotificationPopup
static UNNotificationRequest* popupRequest;
static APPNotificationPopupAnswer popupAnswer;
static NSNumber* popupUpdated;
+ (void)show:(UNNotification*)notification above:(id)controller onAnswer:(APPNotificationPopupAnswer)onAnswer {
    check([controller isEqual:@"controller"], @"the dialog knows the web view");
    popupRequest = notification.request;
    popupAnswer = onAnswer;
}
+ (BOOL)isOpen:(NSNumber*)notificationId { return [popupRequest.options.id isEqual:notificationId]; }
+ (void)update:(UNNotification*)notification { popupUpdated = notification.request.options.id; }
+ (void)close:(NSNumber*)notificationId { if (!notificationId || [self isOpen:notificationId]) popupRequest = nil; }
@end

@interface APPLocalNotification : NSObject <UNUserNotificationCenterDelegate> {
@public
    BOOL isActive;
    BOOL deviceready;
    NSArray* _launchDetails;
}
@property (weak) id<UNUserNotificationCenterDelegate> delegate;
@property NSMutableArray* events;
@property (readonly) id viewController;
- (BOOL)isPluginNotification:(UNNotificationRequest*)request;
- (void)fireEvent:(NSString*)event notification:(UNNotificationRequest*)request;
- (void)fireEvent:(NSString*)event notification:(UNNotificationRequest*)request data:(NSDictionary*)data;
@end
@implementation APPLocalNotification
- (instancetype)init { self = [super init]; if (self) { isActive = YES; deviceready = YES; self.events = [NSMutableArray array]; } return self; }
- (id)viewController { return @"controller"; }
- (void)fireEvent:(NSString*)event notification:(UNNotificationRequest*)request { [self.events addObject:event]; }
- (void)fireEvent:(NSString*)event notification:(UNNotificationRequest*)request data:(NSDictionary*)data { [self.events addObject:event]; }
#include "notification-delegates.inc"
@end

static NotificationProbe* notification(NSString* plugin, BOOL foreground, BOOL silent) {
    UNMutableNotificationContent* content = [UNMutableNotificationContent new];
    content.userInfo = @{ @"meta": @{ @"plugin": plugin }, @"id": @1,
                          @"iOSForeground": @(foreground), @"silent": @(silent) };
    NotificationProbe* result = [NotificationProbe new];
    result.request = [UNNotificationRequest requestWithIdentifier:@"1" content:content trigger:nil];
    return result;
}

static NotificationProbe* pushed(NSDictionary* userInfo) {
    UNMutableNotificationContent* content = [UNMutableNotificationContent new];
    content.userInfo = userInfo;
    NotificationProbe* result = [NotificationProbe new];
    result.request = [UNNotificationRequest requestWithIdentifier:@"1" content:content trigger:(id)[PushTriggerProbe new]];
    return result;
}

int main() { @autoreleasepool {
    APPNotificationOptions* options = [[APPNotificationOptions alloc] initWithDict:@{ @"trigger": @{ @"type": @"calendar" } }];
    check(options.trigger == nil, @"no date or interval must use Apple's immediate nil trigger");
    options = [[APPNotificationOptions alloc] initWithDict:@{ @"trigger": @{ @"in": @2, @"unit": @"minute" } }];
    check([options.trigger isKindOfClass:UNTimeIntervalNotificationTrigger.class], @"relative trigger type");
    check(((UNTimeIntervalNotificationTrigger*)options.trigger).timeInterval == 120, @"relative interval unchanged");
    NSDate* deadline = [NSDate dateWithTimeIntervalSinceNow:30];
    options = [[APPNotificationOptions alloc] initWithDict:@{ @"trigger": @{ @"in": @2, @"unit": @"minute" }, @"relativeTriggerDate": deadline }];
    UNTimeIntervalNotificationTrigger* updated = (id)options.trigger;
    check(fabs([updated.nextTriggerDate timeIntervalSinceDate:deadline]) < 0.1, @"text update preserves original relative deadline");
    check(!options.userInfo[@"relativeTriggerDate"], @"internal deadline is omitted from returned options");
    for (NSNumber* delta in @[@120, @0.75, @(-1), @(-10)]) {
        NSDate* date = [NSDate dateWithTimeIntervalSinceNow:delta.doubleValue];
        options = [[APPNotificationOptions alloc] initWithDict:@{ @"trigger": @{ @"at": @([date timeIntervalSince1970] * 1000) } }];
        UNNotificationTrigger* trigger = options.trigger;
        if (delta.doubleValue > 0) {
            check([trigger isKindOfClass:UNTimeIntervalNotificationTrigger.class], @"future date uses an interval without calendar rounding");
            check(fabs([((UNTimeIntervalNotificationTrigger*)trigger).nextTriggerDate timeIntervalSinceDate:date]) < 0.1, @"future instant preserved including milliseconds");
        } else {
            check(trigger == nil, @"a date accepted by schedule() can become due before native submission");
        }
    }
    options = [[APPNotificationOptions alloc] initWithDict:@{ @"trigger": @{ @"every": @"day", @"at": @1800000000000 } }];
    check([options.trigger isKindOfClass:UNCalendarNotificationTrigger.class] && options.trigger.repeats, @"daily recurrence stays a repeating calendar trigger");

    UNUserNotificationCenter* center = (id)[NSObject new];
    APPLocalNotification* plugin = [APPLocalNotification new];
    PreviousDelegate* previous = [PreviousDelegate new];
    plugin.delegate = previous;
    __block NSUInteger completions = 0;
    __block UNNotificationPresentationOptions flags = 0;
    void (^present)(UNNotificationPresentationOptions) = ^(UNNotificationPresentationOptions value) { completions++; flags = value; };
    void (^respond)(void) = ^{ completions++; };
    NotificationProbe* local = notification(@"cordova-plugin-local-notifications-continued", YES, NO);
    [plugin userNotificationCenter:center willPresentNotification:(id)local withCompletionHandler:present];
    check(completions == 1 && previous.presentations == 0, @"local foreground notification completes once without forwarding");
    check((flags & UNNotificationPresentationOptionBanner) && (flags & UNNotificationPresentationOptionSound), @"banner and sound requested");
    for (NSNumber* silent in @[@NO, @YES]) {
        completions = 0;
        NotificationProbe* hidden = notification(@"cordova-plugin-local-notifications-continued", NO, silent.boolValue);
        [plugin userNotificationCenter:center willPresentNotification:(id)hidden withCompletionHandler:present];
        check(completions == 1 && !(flags & UNNotificationPresentationOptionBanner), @"foreground false or silent suppresses banner");
        check(silent.boolValue ? flags == 0 : (flags & UNNotificationPresentationOptionSound) != 0, @"sound respects silent");
    }
    check([plugin isPluginNotification:notification(@"cordova-plugin-local-notification", YES, NO).request], @"original plugin notifications remain recognized");
    ResponseProbe* response = [ResponseProbe new]; response.notification = local;
    response.actionIdentifier = UNNotificationDefaultActionIdentifier;
    completions = 0;
    [plugin userNotificationCenter:center didReceiveNotificationResponse:(id)response withCompletionHandler:respond];
    check(completions == 1 && previous.responses == 0 && [plugin.events containsObject:@"click"], @"local click completes once and fires local event");

    NotificationProbe* foreign = notification(@"another-plugin", YES, NO);
    // Even remote payloads bearing our metadata belong to the push delegate.
    NotificationProbe* remote = pushed(local.request.content.userInfo);
    for (NotificationProbe* other in @[foreign, remote]) {
        [plugin.events removeAllObjects];
        NSUInteger presentations = previous.presentations, responses = previous.responses;
        completions = 0;
        [plugin userNotificationCenter:center willPresentNotification:(id)other withCompletionHandler:present];
        check(completions == 1 && previous.presentations == presentations + 1 && flags == 0, @"other notification presentation belongs to the previous delegate");
        response.notification = other; completions = 0;
        [plugin userNotificationCenter:center didReceiveNotificationResponse:(id)response withCompletionHandler:respond];
        check(completions == 1 && previous.responses == responses + 1 && plugin.events.count == 0, @"other notification response is forwarded without local events");
    }

    // Unless the server sent the push for this plugin: then it is treated like a local notification.
    for (NSNumber* foreground in @[@YES, @NO]) {
        NSString* json = foreground.boolValue ? @"{\"id\":101,\"http\":{\"url\":\"https://example.com\"}}" : @"{\"id\":101,\"iOSForeground\":false}";
        NotificationProbe* question = pushed(@{ @"aps": @{}, @"local_notification": json });
        APPNotificationOptions* questionOptions = question.request.options;
        check(questionOptions.id.intValue == 101 && !questionOptions.userInfo[@"http"] && !questionOptions.userInfo[@"aps"], @"options come from the push, without the request");
        [plugin.events removeAllObjects];
        NSUInteger presentations = previous.presentations, responses = previous.responses;
        completions = 0;
        [plugin userNotificationCenter:center willPresentNotification:(id)question withCompletionHandler:present];
        check(completions == 1 && previous.presentations == presentations && [plugin.events isEqual:@[@"trigger"]], @"own push is presented by this plugin");
        check(((flags & UNNotificationPresentationOptionBanner) != 0) == foreground.boolValue, @"banner of an own push by default, off with iOSForeground: false");
        response.notification = question; response.actionIdentifier = @"ACT_OK"; completions = 0;
        [plugin userNotificationCenter:center didReceiveNotificationResponse:(id)response withCompletionHandler:respond];
        check(previous.responses == responses && [plugin.events isEqual:(@[@"trigger", @"clear", @"ACT_OK"])], @"button of an own push fires the events of this plugin");
        if (!foreground.boolValue) check(completions == 1, @"a button without a request completes at once");
    }
    // Custom data is stored as JSON text, as schedule() does it in JavaScript
    for (NSString* data in @[@"\"plain text\"", @"{\"a\":[1,null]}", @"[1]", @"5", @"true"]) {
        NSString* json = [NSString stringWithFormat:@"{\"id\":101,\"data\":%@}", data];
        check([pushed(@{ @"local_notification": json }).request.options.userInfo[@"data"] isEqual:data], [@"custom data of a push: " stringByAppendingString:data]);
    }

    // The option popup: a tap on the notification itself opens the dialog, which has the same effect as the buttons.
    NSString* json = @"{\"id\":101,\"title\":\"Are you OK?\",\"popup\":true}";
    UNMutableNotificationContent* scheduled = [UNMutableNotificationContent new];
    scheduled.userInfo = @{ @"id": @101, @"popup": @YES, @"meta": @{ @"plugin": @"cordova-plugin-local-notification" } };
    NotificationProbe* localQuestion = [NotificationProbe new];
    localQuestion.request = [UNNotificationRequest requestWithIdentifier:@"101" content:scheduled trigger:nil];
    for (NotificationProbe* question in @[localQuestion, pushed(@{ @"aps": @{}, @"local_notification": json })]) {
        response.notification = question; response.actionIdentifier = UNNotificationDefaultActionIdentifier;
        [plugin.events removeAllObjects]; completions = 0;
        [plugin userNotificationCenter:center didReceiveNotificationResponse:(id)response withCompletionHandler:respond];
        check(completions == 1 && plugin.events.count == 0 && popupRequest == question.request, @"a tap opens the dialog and is no answer");

        // The dialog puts the notification back
        UNMutableNotificationContent* content = [question.request.content mutableCopy];
        NSMutableDictionary* userInfo = [content.userInfo mutableCopy];
        userInfo[@"isRestored"] = @YES;
        content.userInfo = userInfo;
        NotificationProbe* restored = [NotificationProbe new];
        restored.request = [UNNotificationRequest requestWithIdentifier:@"101" content:content trigger:nil];
        check([plugin isPluginNotification:restored.request] && restored.request.options.popup, @"the restored notification keeps its options");
        check([APPNotificationHttp isPush:restored.request] == (question != localQuestion), @"the restored notification keeps its origin");
        check([restored.request.options.userInfo isEqual:question.request.options.userInfo], @"JavaScript does not see that it was restored");
        popupUpdated = nil; completions = 0;
        [plugin userNotificationCenter:center willPresentNotification:(id)restored withCompletionHandler:present];
        check(completions == 1 && flags == UNNotificationPresentationOptionList && !popupUpdated && plugin.events.count == 0, @"it comes back into the list only");

        popupAnswer(question.request, @"ACT_OK", @"typed");
        check([plugin.events isEqual:(@[@"clear", @"ACT_OK"])], @"a button in the dialog fires the same events");
        popupRequest = nil; completions = 0;
        [plugin userNotificationCenter:center willPresentNotification:(id)restored withCompletionHandler:present];
        check(completions == 1 && flags == UNNotificationPresentationOptionNone, @"it does not come back after the answer");

        // The restored one works like the first one
        response.notification = restored;
        [plugin userNotificationCenter:center didReceiveNotificationResponse:(id)response withCompletionHandler:respond];
        check(popupRequest == restored.request, @"the restored notification opens the dialog again");
        [plugin.events removeAllObjects];
        response.actionIdentifier = @"ACT_OK";
        [plugin userNotificationCenter:center didReceiveNotificationResponse:(id)response withCompletionHandler:respond];
        check(!popupRequest && [plugin.events isEqual:(@[@"clear", @"ACT_OK"])], @"a button in the notification closes the dialog");

        [plugin userNotificationCenter:center willPresentNotification:(id)question withCompletionHandler:present];
        check([popupUpdated isEqual:@101] && (flags & UNNotificationPresentationOptionSound), @"the dialog learns about a new notification, which is presented as usual");
        // Without buttons the dialog hands the tap back
        response.notification = question; response.actionIdentifier = UNNotificationDefaultActionIdentifier;
        [plugin userNotificationCenter:center didReceiveNotificationResponse:(id)response withCompletionHandler:respond];
        [plugin.events removeAllObjects];
        popupAnswer(question.request, UNNotificationDefaultActionIdentifier, nil);
        check([plugin.events isEqual:(@[@"clear", @"click"])], @"without buttons it is an ordinary click");
        popupRequest = nil;
    }

    // At the launch of the app the sender goes in front of the push plugin.
    NSURL* nowhere = [NSURL fileURLWithPath:@"/nonexistent"];
    APPNotificationHttp* http = [[APPNotificationHttp alloc] initWithDirectory:nowhere];
    CenterProbe* launch = [CenterProbe new];
    launch.delegate = previous;
    [http installIn:(id)launch];
    check(launch.delegate == http, @"the sender is the first delegate until the plugin exists");
    NSUInteger before = previous.presentations;
    completions = 0;
    [http userNotificationCenter:center willPresentNotification:(id)foreign withCompletionHandler:present];
    check(completions == 1 && previous.presentations == before + 1, @"other notifications go on to the push plugin");
    [http userNotificationCenter:center willPresentNotification:(id)local withCompletionHandler:present];
    check(completions == 2 && previous.presentations == before + 1 && (flags & UNNotificationPresentationOptionBanner), @"own notifications get a banner");
    // cordova-ios 7 creates the plugin earlier. It has to stay the first delegate, or JavaScript gets no events.
    [http takeEarlyResponses];
    launch.delegate = plugin;
    [http installIn:(id)launch];
    check(launch.delegate == (id)plugin, @"the plugin stays the first delegate");
    completions = 0; flags = UNNotificationPresentationOptionBanner;
    [[[APPNotificationHttp alloc] initWithDirectory:nowhere] userNotificationCenter:center willPresentNotification:(id)foreign withCompletionHandler:present];
    check(completions == 1 && flags == 0, @"without another delegate other notifications stay hidden in the foreground, as iOS does it");

    NSObject* optional = [NSObject new];
    for (id delegate in @[optional, NSNull.null]) {
        plugin.delegate = delegate == NSNull.null ? nil : delegate;
        completions = 0;
        [plugin userNotificationCenter:center willPresentNotification:(id)remote withCompletionHandler:present];
        check(completions == 1 && flags == 0, @"missing optional presentation method has safe completion");
        response.notification = remote; completions = 0;
        [plugin userNotificationCenter:center didReceiveNotificationResponse:(id)response withCompletionHandler:respond];
        check(completions == 1, @"missing optional response method has safe completion");
    }
    puts("IOS_NOTIFICATION_DELIVERY_PASS");
    return 0;
} }
