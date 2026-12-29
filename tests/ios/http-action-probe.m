// Runs the production class APPNotificationHttp on macOS against the server of ios-http-action.test.js.
// Arguments: server url, storage directory, scenario. Prints one JSON line.
#import <Foundation/Foundation.h>
#import "APPNotificationHttp.h"

@interface APPNotificationHttp (Probe)
- (NSURLSession*)backgroundSession;
@end

// A command line tool has no background session. Keep the hand-over, replace the session.
@interface ProbeHttp : APPNotificationHttp
@property NSURLSession* upload;
@end
@implementation ProbeHttp
- (NSURLSession*)backgroundSession {
    if (!self.upload) self.upload = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration
                                                                  delegate:self delegateQueue:nil];
    return self.upload;
}
@end

@interface FakeNotification : NSObject
@property id request;
@end
@implementation FakeNotification @end
@interface FakeResponse : NSObject
@property FakeNotification* notification;
@property NSString* actionIdentifier;
@end
@implementation FakeResponse @end

@interface NextDelegate : NSObject <UNUserNotificationCenterDelegate>
@property NSUInteger responses;
@end
@implementation NextDelegate
- (void)userNotificationCenter:(UNUserNotificationCenter*)center didReceiveNotificationResponse:(UNNotificationResponse*)response withCompletionHandler:(void (^)(void))done {
    self.responses++;
    done();
}
@end

static id response(NSString* plugin, NSString* action, NSDictionary* http) {
    UNMutableNotificationContent* content = [UNMutableNotificationContent new];
    NSMutableDictionary* info = [@{ @"id": @101, @"meta": @{ @"plugin": plugin } } mutableCopy];
    if (http) info[@"http"] = [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:http options:0 error:NULL] encoding:NSUTF8StringEncoding];
    content.userInfo = info;
    FakeResponse* fake = [FakeResponse new];
    fake.notification = [FakeNotification new];
    fake.notification.request = [UNNotificationRequest requestWithIdentifier:@"101" content:content trigger:nil];
    fake.actionIdentifier = action;
    return fake;
}

static void spin(BOOL (^until)(void), NSTimeInterval seconds) {
    NSDate* end = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (!until() && end.timeIntervalSinceNow > 0) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
}

int main(int argc, const char** argv) { @autoreleasepool {
    NSString* url = @(argv[1]);
    NSURL* directory = [NSURL fileURLWithPath:@(argv[2])];
    NSString* scenario = @(argv[3]);
    NSString* own = @"cordova-plugin-local-notification";
    ProbeHttp* http = [[ProbeHttp alloc] initWithDirectory:directory];
    NextDelegate* next = [NextDelegate new];
    [http setValue:next forKey:@"next"];
    [http setValue:@3 forKey:@"directRetryTime"];
    UNUserNotificationCenter* center = (id)[NSObject new];
    __block NSUInteger completions = 0;
    void (^done)(void) = ^{ completions++; if (!NSThread.isMainThread) abort(); };

    NSMutableDictionary* option = [@{ @"url": url, @"method": @"POST", @"headers": @{ @"Authorization": @"Bearer secret" }, @"body": @{ @"visit": @7 } } mutableCopy];
    if ([scenario isEqual:@"filtered"]) option[@"actions"] = @[@"ACT_PANIC"];
    if ([scenario isEqual:@"expired"]) option[@"expiresAt"] = @1000;

    if ([scenario isEqual:@"flush"]) {
        [http flush];
        spin(^BOOL { return [http.results.lastObject[@"state"] isEqual:@"sent"]; }, 5);
    } else {
        NSString* action = [scenario isEqual:@"click"] ? UNNotificationDefaultActionIdentifier : @"ACT_OK";
        id tapped = response([scenario isEqual:@"foreign"] ? @"another-plugin" : own, action, [scenario isEqual:@"plain"] ? nil : option);
        [http userNotificationCenter:center didReceiveNotificationResponse:tapped withCompletionHandler:done];
        spin(^BOOL { return completions > 0; }, 10);
        spin(^BOOL { return completions > 1; }, 0.3);
    }
    NSDictionary* output = @{ @"completions": @(completions), @"forwarded": @(next.responses),
                              @"early": @([http takeEarlyResponses].count), @"results": http.results };
    puts([[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:output options:0 error:NULL] encoding:NSUTF8StringEncoding].UTF8String);
    return 0;
} }
