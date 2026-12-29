// Runs the production class APPNotificationHttp on macOS against the server of ios-http-action.test.js.
// Arguments: server url, storage directory, scenario, for the scenario "push" also the custom keys of the push as JSON.
// Prints one JSON line.
#import <Foundation/Foundation.h>
#import "APPNotificationHttp.h"
#import <sys/stat.h>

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
// The system follows redirects of a background session without asking the delegate
- (void)URLSession:(NSURLSession*)session task:(NSURLSessionTask*)task willPerformHTTPRedirection:(NSHTTPURLResponse*)response
        newRequest:(NSURLRequest*)request completionHandler:(void (^)(NSURLRequest*))completionHandler {
    if (session == self.upload) completionHandler(request);
    else [super URLSession:session task:task willPerformHTTPRedirection:response newRequest:request completionHandler:completionHandler];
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

// iOS creates the trigger of a push, there is no public initializer
@interface FakePushTrigger : NSObject <NSCopying> @end
@implementation FakePushTrigger
- (BOOL)isKindOfClass:(Class)type { return type == UNPushNotificationTrigger.class || [super isKindOfClass:type]; }
- (id)copyWithZone:(NSZone*)zone { return self; }
@end

@interface NextDelegate : NSObject <UNUserNotificationCenterDelegate>
@property NSUInteger responses;
@end
@implementation NextDelegate
- (void)userNotificationCenter:(UNUserNotificationCenter*)center didReceiveNotificationResponse:(UNNotificationResponse*)response withCompletionHandler:(void (^)(void))done {
    self.responses++;
    done();
}
@end

static id response(NSDictionary* info, id trigger, NSString* action) {
    UNMutableNotificationContent* content = [UNMutableNotificationContent new];
    content.userInfo = info;
    FakeResponse* fake = [FakeResponse new];
    fake.notification = [FakeNotification new];
    fake.notification.request = [UNNotificationRequest requestWithIdentifier:@"101" content:content trigger:trigger];
    fake.actionIdentifier = action;
    return fake;
}

/** What schedule() stores. */
static NSDictionary* scheduled(NSString* plugin, NSDictionary* http) {
    NSMutableDictionary* info = [@{ @"id": @101, @"meta": @{ @"plugin": plugin } } mutableCopy];
    if (http) info[@"http"] = [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:http options:0 error:NULL] encoding:NSUTF8StringEncoding];
    return info;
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
    // The system takes over after the first attempt
    BOOL isHandOver = [@[@"handover", @"unlock"] containsObject:scenario];
    [http setValue:isHandOver ? @0 : @3 forKey:@"directRetryTime"];
    UNUserNotificationCenter* center = (id)[NSObject new];
    __block NSUInteger completions = 0;
    void (^done)(void) = ^{ completions++; if (!NSThread.isMainThread) abort(); };

    NSMutableDictionary* option = [@{ @"url": url, @"method": @"POST", @"headers": @{ @"Authorization": @"Bearer secret" }, @"body": @{ @"visit": @7 } } mutableCopy];
    if ([scenario isEqual:@"filtered"]) option[@"actions"] = @[@"ACT_PANIC"];
    if ([scenario isEqual:@"expired"]) option[@"expiresAt"] = @1000;

    BOOL (^isSent)(void) = ^BOOL { return [http.results.lastObject[@"state"] isEqual:@"sent"]; };
    if ([scenario isEqual:@"flush"]) {
        [http flush];
        spin(isSent, 5);
    } else {
        NSString* action = [scenario isEqual:@"click"] ? UNNotificationDefaultActionIdentifier : @"ACT_OK";
        id tapped;
        if ([scenario isEqual:@"push"]) {
            NSMutableDictionary* info = [NSJSONSerialization JSONObjectWithData:[@(argv[4]) dataUsingEncoding:NSUTF8StringEncoding] options:NSJSONReadingMutableContainers error:NULL];
            info[@"aps"] = @{ @"alert": @{ @"title": @"Are you OK?" }, @"category": @"ARE_YOU_OK" };
            tapped = response(info, [FakePushTrigger new], action);
        } else {
            tapped = response(scheduled([scenario isEqual:@"foreign"] ? @"another-plugin" : own, [scenario isEqual:@"plain"] ? nil : option), nil, action);
        }
        [http userNotificationCenter:center didReceiveNotificationResponse:tapped withCompletionHandler:done];
        spin(^BOOL { return completions > 0; }, 10);
        spin(^BOOL { return completions > 1; }, 0.3);
        if ([scenario isEqual:@"handover"]) spin(^BOOL { return ![http.results.lastObject[@"state"] isEqual:@"pending"]; }, 5);
        if ([scenario isEqual:@"unlock"]) {
            chmod([directory URLByAppendingPathComponent:@"requests.json"].fileSystemRepresentation, 0600);
            [http flush];
            spin(isSent, 5);
        }
    }
    NSDictionary* output = @{ @"completions": @(completions), @"forwarded": @(next.responses),
                              @"early": @([http takeEarlyResponses].count), @"results": http.results };
    puts([[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:output options:0 error:NULL] encoding:NSUTF8StringEncoding].UTF8String);
    return 0;
} }
