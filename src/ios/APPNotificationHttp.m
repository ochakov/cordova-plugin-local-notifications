/*
 * Apache 2.0 License
 *
 * Sends the answer of a notification button to a server without opening the app.
 */

#import "APPNotificationHttp.h"

#if TARGET_OS_IOS
#import <UIKit/UIKit.h>
#endif

NSString* const APPNotificationHttpDidFinishNotification = @"APPNotificationHttpDidFinishNotification";

// The app gets only a short time in the background, so an attempt must not hang.
static NSTimeInterval const kAttemptTimeout = 15;
// How long after a tap a temporary error of the server is tried again before the system takes over.
static NSTimeInterval const kDirectRetryTime = 8;
static NSTimeInterval const kDirectRetryDelay = 2;
// Time for the system to report uploads that ended while the app was not running.
static NSTimeInterval const kBackgroundResultTime = 1;
static NSTimeInterval const kDefaultLifetime = 24 * 60 * 60;
static NSUInteger const kMaxEntries = 100;

/** Space at the ends has no meaning in HTTP, but a token often ends with a line break, for example from a Base64 encoder. */
static NSString* headerValue(id value)
{
    return [[NSString stringWithFormat:@"%@", value] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

/**
 * The url as the system requests it: host in lowercase and at least "/" as path. Any other url in the response is a
 * redirect then. nil if it is not an http url.
 */
static NSURL* requestURL(id value)
{
    if (![value isKindOfClass:NSString.class]) return nil;
    NSURLComponents* url = [NSURLComponents componentsWithString:value];
    url.scheme = url.scheme.lowercaseString;
    if (!url.host.length || ![@[@"http", @"https"] containsObject:url.scheme ?: @""]) return nil;
    url.host = url.host.lowercaseString;
    if (!url.path.length) url.path = @"/";
    return url.URL;
}

typedef NS_ENUM(NSInteger, APPHttpOutcome) { APPHttpSent, APPHttpRetry, APPHttpFailed };

@interface APPNotificationHttp ()
@property (weak) id<UNUserNotificationCenterDelegate> next;
@property NSTimeInterval directRetryTime;
@end

@implementation APPNotificationHttp {
    NSURL* _directory;
    dispatch_queue_t _queue;                 // guards everything below
    NSOperationQueue* _callbackQueue;
    NSMutableArray<NSMutableDictionary*>* _entries;    // nil while the file cannot be read, see -load
    NSMutableArray<NSMutableDictionary*>* _unstored;   // taps of that time
    NSMutableSet<NSString*>* _sending;       // request ids with a direct attempt under way
    NSURLSession* _direct;
    NSURLSession* _background;
    NSMutableArray<UNNotificationResponse*>* _early;   // main thread only
    BOOL _pluginReady;                                 // main thread only
}

#pragma mark - Life cycle

#if TARGET_OS_IOS
/**
 * UIKit posts this notification after application:didFinishLaunchingWithOptions: returned.
 * firebasex has set its delegate by then, whichever swizzle ran first.
 */
+ (void) load
{
    NSNotificationCenter* center = [NSNotificationCenter defaultCenter];
    [center addObserverForName:UIApplicationDidFinishLaunchingNotification object:nil queue:nil
                    usingBlock:^(NSNotification* note) { [[self sharedInstance] installIn:[UNUserNotificationCenter currentNotificationCenter]]; }];
    [center addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:nil
                    usingBlock:^(NSNotification* note) { [[self sharedInstance] flush]; }];
}
#endif

/** At the launch of the app. */
- (void) installIn:(UNUserNotificationCenter*)center
{
    // cordova-ios 7 has created the plugin by now. Then the plugin is the first delegate and uses this object by itself.
    if (!_pluginReady) {
        self.next = center.delegate;
        center.delegate = self;
        NSLog(@"LocalNotificationHttp: installed in front of %@", NSStringFromClass([(NSObject*)self.next class]));
    }
    [self flush];
}

+ (instancetype) sharedInstance
{
    static APPNotificationHttp* instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURL* support = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
        instance = [[self alloc] initWithDirectory:[support URLByAppendingPathComponent:@"LocalNotificationHttp" isDirectory:YES]];
    });
    return instance;
}

- (instancetype) initWithDirectory:(NSURL*)directory
{
    if (!(self = [super init])) return nil;
    _directory = directory;
    _directRetryTime = kDirectRetryTime;
    _queue = dispatch_queue_create("de.appplant.localnotification.http", DISPATCH_QUEUE_SERIAL);
    _callbackQueue = [[NSOperationQueue alloc] init];
    _callbackQueue.underlyingQueue = _queue;
    _early = [NSMutableArray array];
    _sending = [NSMutableSet set];
    _unstored = [NSMutableArray array];

    NSURLSessionConfiguration* config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    config.timeoutIntervalForRequest = kAttemptTimeout;
    config.timeoutIntervalForResource = kAttemptTimeout;
    config.HTTPShouldSetCookies = NO;
    _direct = [NSURLSession sessionWithConfiguration:config delegate:self delegateQueue:_callbackQueue];
    return self;
}

#pragma mark - UNUserNotificationCenterDelegate

+ (NSDictionary*) optionsOf:(UNNotificationRequest*)request
{
    NSDictionary* info = request.content.userInfo;
    if ([self isPush:request]) {
        NSMutableDictionary* options = [self dictionaryFromJSON:info[@"local_notification"]];
        if (![options[@"id"] isKindOfClass:NSNumber.class]) return nil;
        // What schedule() does in JavaScript: set this default, and store custom data as JSON text
        if (!options[@"iOSForeground"]) options[@"iOSForeground"] = @YES;
        if (options[@"data"]) options[@"data"] = [self JSONFromValue:options[@"data"]];
        return options;
    }
    id meta = info[@"meta"];
    if (![meta isKindOfClass:NSDictionary.class]) return nil;
    id plugin = meta[@"plugin"];
    return [plugin isEqual:@"cordova-plugin-local-notification"] ||
           [plugin isEqual:@"cordova-plugin-local-notifications-continued"] ? info : nil;
}

+ (BOOL) isPluginNotification:(UNNotificationRequest*)request
{
    return [self optionsOf:request] != nil;
}

+ (BOOL) isPush:(UNNotificationRequest*)request
{
    NSDictionary* info = request.content.userInfo;
    return [request.trigger isKindOfClass:UNPushNotificationTrigger.class] || (info[@"isRestored"] && info[@"local_notification"]);
}

+ (NSString*) textOf:(UNNotificationResponse*)response
{
    return [response isKindOfClass:UNTextInputNotificationResponse.class] ? ((UNTextInputNotificationResponse*)response).userText : nil;
}

/** A JSON object, as text or already parsed. null counts as missing, as on Android. nil if it is anything else. */
+ (NSMutableDictionary*) dictionaryFromJSON:(id)value
{
    if ([value isKindOfClass:NSString.class]) {
        value = [NSJSONSerialization JSONObjectWithData:[value dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
    }
    if (![value isKindOfClass:NSDictionary.class]) return nil;
    NSMutableDictionary* result = [value mutableCopy];
    [result removeObjectsForKeys:[value allKeysForObject:NSNull.null]];
    return result;
}

/** Any JSON value as text. Before iOS 13 only a whole array or object can be converted. */
+ (NSString*) JSONFromValue:(id)value
{
    NSData* data = [NSJSONSerialization dataWithJSONObject:@[value] options:0 error:NULL];
    NSString* array = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    return [array substringWithRange:NSMakeRange(1, array.length - 2)];
}

/** Only reached while no plugin instance is in front of this object. */
- (void) userNotificationCenter:(UNUserNotificationCenter*)center
 didReceiveNotificationResponse:(UNNotificationResponse*)response
          withCompletionHandler:(void (^)(void))completionHandler
{
    if (![APPNotificationHttp isPluginNotification:response.notification.request]) {
        id<UNUserNotificationCenterDelegate> next = self.next;
        if ([next respondsToSelector:_cmd]) {
            [next userNotificationCenter:center didReceiveNotificationResponse:response withCompletionHandler:completionHandler];
        } else {
            completionHandler();
        }
        return;
    }
    if (!_pluginReady) [_early addObject:response];
    [self handleResponse:response completionHandler:completionHandler];
}

- (void) userNotificationCenter:(UNUserNotificationCenter*)center
        willPresentNotification:(UNNotification*)notification
          withCompletionHandler:(void (^)(UNNotificationPresentationOptions))completionHandler
{
    if (![APPNotificationHttp isPluginNotification:notification.request]) {
        id<UNUserNotificationCenterDelegate> next = self.next;
        if ([next respondsToSelector:_cmd]) {
            [next userNotificationCenter:center willPresentNotification:notification withCompletionHandler:completionHandler];
        } else {
            completionHandler(UNNotificationPresentationOptionNone);
        }
        return;
    }
    completionHandler(UNNotificationPresentationOptionList | UNNotificationPresentationOptionBanner |
                      UNNotificationPresentationOptionSound);
}

- (NSArray<UNNotificationResponse*>*) takeEarlyResponses
{
    NSArray* responses = [_early copy];
    [_early removeAllObjects];
    _pluginReady = YES;
    return responses;
}

#pragma mark - Requests

- (void) handleResponse:(UNNotificationResponse*)response completionHandler:(void (^)(void))completionHandler
{
    [self handleAction:response.actionIdentifier text:[APPNotificationHttp textOf:response] of:response.notification.request
     completionHandler:completionHandler];
}

- (void) handleAction:(NSString*)action text:(NSString*)text of:(UNNotificationRequest*)request completionHandler:(void (^)(void))completionHandler
{
    NSMutableDictionary* entry = [self entryForAction:action text:text of:request];
    if (!entry) {
        completionHandler();
        return;
    }
    NSLog(@"LocalNotificationHttp: %@ tapped, request %@", entry[@"action"], entry[@"requestId"]);

    void (^done)(void) = [self keepAwakeUntil:completionHandler];
    dispatch_async(_queue, ^{
        [self load];
        [(self->_entries ?: self->_unstored) addObject:entry];
        [self trim];
        [self save];
        [self sendNow:entry retryUntil:[NSDate dateWithTimeIntervalSinceNow:self.directRetryTime] completion:done];
    });
}

/** The entry to store for this tap, or nil if its button does not send anything. */
- (NSMutableDictionary*) entryForAction:(NSString*)action text:(NSString*)text of:(UNNotificationRequest*)request
{
    NSDictionary* options = [APPNotificationHttp optionsOf:request];
    NSDictionary* http = [APPNotificationHttp dictionaryFromJSON:options[@"http"]];
    if (!http) return nil;
    // Tapping the notification itself or dismissing it is not an answer.
    if ([action isEqual:UNNotificationDefaultActionIdentifier] || [action isEqual:UNNotificationDismissActionIdentifier]) return nil;
    if ([http[@"actions"] isKindOfClass:NSArray.class] && ![http[@"actions"] containsObject:action]) return nil;

    NSMutableDictionary* entry = [NSMutableDictionary dictionary];
    entry[@"requestId"] = [NSUUID UUID].UUIDString.lowercaseString;
    entry[@"notification"] = options[@"id"];
    entry[@"action"] = action;
    entry[@"tappedAt"] = [self now];
    entry[@"expiresAt"] = [http[@"expiresAt"] isKindOfClass:NSNumber.class] ? http[@"expiresAt"]
        : @([[self now] longLongValue] + (long long)(kDefaultLifetime * 1000));
    entry[@"state"] = @"pending";
    entry[@"attempts"] = @0;
    entry[@"url"] = http[@"url"];
    entry[@"method"] = http[@"method"] ?: @"POST";
    entry[@"headers"] = [http[@"headers"] isKindOfClass:NSDictionary.class] ? http[@"headers"] : @{};
    entry[@"body"] = http[@"body"];
    entry[@"text"] = text;
    return entry;
}

- (NSMutableURLRequest*) requestForEntry:(NSMutableDictionary*)entry body:(NSData**)body
{
    entry[@"attempts"] = @([entry[@"attempts"] integerValue] + 1);
    NSMutableDictionary* json = [NSMutableDictionary dictionary];
    for (NSString* key in @[@"requestId", @"notification", @"action", @"tappedAt", @"text", @"body"]) json[key] = entry[key];
    json[@"attempt"] = entry[@"attempts"];
    json[@"platform"] = @"iOS";
    *body = [NSJSONSerialization dataWithJSONObject:json options:0 error:NULL];

    NSMutableURLRequest* request = [NSMutableURLRequest requestWithURL:requestURL(entry[@"url"])];
    request.HTTPMethod = entry[@"method"];
    [request setValue:@"application/json; charset=utf-8" forHTTPHeaderField:@"Content-Type"];
    [entry[@"headers"] enumerateKeysAndObjectsUsingBlock:^(NSString* name, id value, BOOL* stop) {
        [request setValue:headerValue(value) forHTTPHeaderField:name];
    }];
    [request setValue:entry[@"requestId"] forHTTPHeaderField:@"Idempotency-Key"];
    return request;
}

- (APPHttpOutcome) outcomeOfStatus:(NSInteger)status error:(NSError*)error
{
    if (error) return APPHttpRetry;
    if (status >= 200 && status < 300) return APPHttpSent;
    return status == 408 || status == 429 || status >= 500 ? APPHttpRetry : APPHttpFailed;
}

/** Attempts while the app is awake. What still fails then goes to the background session. */
- (void) sendNow:(NSMutableDictionary*)entry retryUntil:(NSDate*)deadline completion:(void (^)(void))completion
{
    [_sending addObject:entry[@"requestId"]];
    void (^ended)(void) = ^{
        [self->_sending removeObject:entry[@"requestId"]];
        completion();
    };
    if (![entry[@"state"] isEqual:@"pending"] || [self finishIfExpired:entry] || [self finishIfInvalid:entry]) { ended(); return; }

    NSData* body;
    NSMutableURLRequest* request = [self requestForEntry:entry body:&body];
    request.HTTPBody = body;
    [[_direct dataTaskWithRequest:request completionHandler:^(NSData* data, NSURLResponse* response, NSError* error) {
        // The result of an earlier background upload came in first
        if (![entry[@"state"] isEqual:@"pending"]) { ended(); return; }
        NSInteger status = error ? 0 : ((NSHTTPURLResponse*)response).statusCode;
        APPHttpOutcome outcome = [self outcomeOfStatus:status error:error];
        [self record:entry status:status error:error];
        if (outcome != APPHttpRetry) {
            [self finish:entry state:outcome == APPHttpSent ? @"sent" : @"failed"];
            ended();
        } else if (!error && deadline.timeIntervalSinceNow > 0) {
            // The network works, the server has a temporary problem.
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kDirectRetryDelay * NSEC_PER_SEC)), self->_queue, ^{
                [self sendNow:entry retryUntil:deadline completion:completion];
            });
        } else {
            [self handOver:entry];
            ended();
        }
    }] resume];
}

/** Let the system send the request, also while this app is suspended or not running. */
- (void) handOver:(NSMutableDictionary*)entry
{
    NSData* body;
    NSMutableURLRequest* request = [self requestForEntry:entry body:&body];
    NSURL* file = [self fileForEntry:entry];
    if (![body writeToURL:file options:NSDataWritingAtomic | [self protection] error:NULL]) return;
    NSURLSessionUploadTask* task = [[self backgroundSession] uploadTaskWithRequest:request fromFile:file];
    task.taskDescription = entry[@"requestId"];
    [task resume];
    [self save];
    NSLog(@"LocalNotificationHttp: request %@ handed over to the background session", entry[@"requestId"]);
}

- (void) flush
{
    dispatch_async(_queue, ^{
        [self load];
        NSPredicate* isPending = [NSPredicate predicateWithFormat:@"state == 'pending'"];
        if (![self->_entries filteredArrayUsingPredicate:isPending].count) return;

        // Creating this session again delivers the results of finished uploads, see didCompleteWithError.
        NSURLSession* session = [self backgroundSession];
        void (^done)(void) = [self keepAwakeUntil:^{}];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kBackgroundResultTime * NSEC_PER_SEC)), self->_queue, ^{
            // Take the other uploads back: the app is awake, so an attempt right now is faster.
            // A request that gets through twice all the same carries the same Idempotency-Key.
            [session getAllTasksWithCompletionHandler:^(NSArray<NSURLSessionTask*>* tasks) {
                for (NSURLSessionTask* task in tasks) [task cancel];
                dispatch_async(self->_queue, ^{
                    for (NSMutableDictionary* entry in [self->_entries filteredArrayUsingPredicate:isPending]) {
                        if ([self->_sending containsObject:entry[@"requestId"]]) continue;
                        [self sendNow:entry retryUntil:NSDate.distantPast completion:[self keepAwakeUntil:^{}]];
                    }
                    done();
                });
            }];
        });
    });
}

- (NSURLSession*) backgroundSession
{
    if (!_background) {
        NSString* name = [NSString stringWithFormat:@"%@.localnotification.http", NSBundle.mainBundle.bundleIdentifier];
        NSURLSessionConfiguration* config = [NSURLSessionConfiguration backgroundSessionConfigurationWithIdentifier:name];
        config.sessionSendsLaunchEvents = NO;
        config.discretionary = NO;
        config.timeoutIntervalForResource = kDefaultLifetime;
        config.HTTPShouldSetCookies = NO;
        _background = [NSURLSession sessionWithConfiguration:config delegate:self delegateQueue:_callbackQueue];
    }
    return _background;
}

/** A redirect to a login page would answer with 200 although nothing was stored. */
- (void) URLSession:(NSURLSession*)session task:(NSURLSessionTask*)task willPerformHTTPRedirection:(NSHTTPURLResponse*)response
         newRequest:(NSURLRequest*)request completionHandler:(void (^)(NSURLRequest*))completionHandler
{
    completionHandler(nil);
}

/** Result of a background upload, delivered now or when the session is created again after a launch. */
- (void) URLSession:(NSURLSession*)session task:(NSURLSessionTask*)task didCompleteWithError:(NSError*)error
{
    if (error.code == NSURLErrorCancelled) return;
    for (NSMutableDictionary* entry in _entries ?: _unstored) {
        if (![entry[@"requestId"] isEqual:task.taskDescription] || ![entry[@"state"] isEqual:@"pending"]) continue;
        NSInteger status = error ? 0 : ((NSHTTPURLResponse*)task.response).statusCode;
        // The system follows redirects in a background session without asking
        if (!error && ![task.response.URL isEqual:task.originalRequest.URL]) status = 302;
        APPHttpOutcome outcome = [self outcomeOfStatus:status error:error];
        [self record:entry status:status error:error];
        if (outcome != APPHttpRetry) [self finish:entry state:outcome == APPHttpSent ? @"sent" : @"failed"];
        return;
    }
}

#pragma mark - Results

- (void) record:(NSMutableDictionary*)entry status:(NSInteger)status error:(NSError*)error
{
    entry[@"status"] = status ? @(status) : nil;
    entry[@"error"] = error ? [NSString stringWithFormat:@"%@ %ld", error.domain, (long)error.code] : nil;
    [self save];
    NSLog(@"LocalNotificationHttp: request %@ attempt %@: %@", entry[@"requestId"], entry[@"attempts"], entry[@"error"] ?: entry[@"status"]);
}

- (BOOL) finishIfExpired:(NSMutableDictionary*)entry
{
    if ([entry[@"expiresAt"] longLongValue] > [[self now] longLongValue]) return NO;
    entry[@"error"] = @"expired";
    [self finish:entry state:@"failed"];
    return YES;
}

/** schedule() checks the request in JavaScript, but nobody has checked one that came as a push. */
- (BOOL) finishIfInvalid:(NSMutableDictionary*)entry
{
    NSString* error = !requestURL(entry[@"url"]) ? @"invalid url" : ![@[@"POST", @"PUT", @"PATCH"] containsObject:entry[@"method"]] ? @"invalid method" : nil;
    for (NSString* name in entry[@"headers"]) {
        // iOS would leave this header out. Only the name in the error, the value may be a token
        NSRange lineBreak = [headerValue(entry[@"headers"][name]) rangeOfCharacterFromSet:NSCharacterSet.newlineCharacterSet];
        if (lineBreak.location != NSNotFound) error = [@"invalid header " stringByAppendingString:name];
    }
    if (!error) return NO;
    entry[@"error"] = error;
    [self finish:entry state:@"failed"];
    return YES;
}

/** Final state: keep the result for JavaScript, drop everything that may be secret. */
- (void) finish:(NSMutableDictionary*)entry state:(NSString*)state
{
    entry[@"state"] = state;
    entry[@"finishedAt"] = [self now];
    [entry removeObjectsForKeys:@[@"url", @"method", @"headers", @"body", @"text"]];
    [NSFileManager.defaultManager removeItemAtURL:[self fileForEntry:entry] error:NULL];
    [self save];
    NSDictionary* result = [entry copy];
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter postNotificationName:APPNotificationHttpDidFinishNotification object:self userInfo:result];
    });
}

- (NSArray<NSDictionary*>*) results
{
    __block NSMutableArray* results = [NSMutableArray array];
    dispatch_sync(_queue, ^{
        [self load];
        for (NSDictionary* entry in self->_entries) {
            NSMutableDictionary* result = [entry mutableCopy];
            [result removeObjectsForKeys:@[@"url", @"method", @"headers", @"body", @"text"]];
            [results addObject:result];
        }
    });
    return results;
}

/** The oldest finished entries go first. */
- (void) trim
{
    for (NSMutableDictionary* entry in [_entries copy]) {
        if (_entries.count <= kMaxEntries) return;
        if (![entry[@"state"] isEqual:@"pending"]) [_entries removeObjectIdenticalTo:entry];
    }
}

- (void) clearResults
{
    dispatch_sync(_queue, ^{
        [self load];
        [self->_entries filterUsingPredicate:[NSPredicate predicateWithFormat:@"state == 'pending'"]];
        [self save];
    });
}

#pragma mark - Storage

- (NSURL*) fileForEntry:(NSDictionary*)entry
{
    return [_directory URLByAppendingPathComponent:[entry[@"requestId"] stringByAppendingPathExtension:@"json"]];
}

- (NSDataWritingOptions) protection
{
#if TARGET_OS_IOS
    return NSDataWritingFileProtectionCompleteUntilFirstUserAuthentication;
#else
    return 0;
#endif
}

/**
 * Read the stored requests once. The file is locked between a restart of the phone and the
 * first unlock: _entries stays nil then, so that a later save does not overwrite the file.
 * A tap of that time gets its direct attempts. If they fail, only this process knows it until the file can be read.
 */
- (void) load
{
    if (_entries) return;
    NSError* error;
    NSData* data = [NSData dataWithContentsOfURL:[_directory URLByAppendingPathComponent:@"requests.json"] options:0 error:&error];
    if (!data && error.code != NSFileReadNoSuchFileError) return;
    id entries = data ? [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:NULL] : nil;
    _entries = [entries isKindOfClass:NSMutableArray.class] ? entries : [NSMutableArray array];
    if (!_unstored.count) return;
    [_entries addObjectsFromArray:_unstored];
    [_unstored removeAllObjects];
    [self save];
}

- (void) save
{
    if (!_entries) return;
    [NSFileManager.defaultManager createDirectoryAtURL:_directory withIntermediateDirectories:YES attributes:nil error:NULL];
    [_directory setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:NULL];
    NSData* data = [NSJSONSerialization dataWithJSONObject:_entries options:0 error:NULL];
    [data writeToURL:[_directory URLByAppendingPathComponent:@"requests.json"]
             options:NSDataWritingAtomic | [self protection] error:NULL];
}

#pragma mark - Helper

- (NSNumber*) now
{
    return @((long long)(NSDate.date.timeIntervalSince1970 * 1000));
}

/** Wrap a completion handler: keeps the app awake until it is called, calls it once and on the main queue. */
- (void (^)(void)) keepAwakeUntil:(void (^)(void))completionHandler
{
    __block BOOL called = NO;
#if TARGET_OS_IOS
    __block UIBackgroundTaskIdentifier task = UIBackgroundTaskInvalid;
#endif
    void (^done)(void) = ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            if (called) return;
            called = YES;
            completionHandler();
#if TARGET_OS_IOS
            [UIApplication.sharedApplication endBackgroundTask:task];
#endif
        });
    };
#if TARGET_OS_IOS
    task = [UIApplication.sharedApplication beginBackgroundTaskWithName:@"LocalNotificationHttp" expirationHandler:^{
        NSLog(@"LocalNotificationHttp: out of background time");
        if (!called) { called = YES; completionHandler(); }
        [UIApplication.sharedApplication endBackgroundTask:task];
    }];
#endif
    return done;
}

@end
