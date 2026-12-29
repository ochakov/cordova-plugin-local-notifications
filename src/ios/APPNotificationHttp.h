/*
 * Apache 2.0 License
 *
 * Sends the answer of a notification button to a server without opening the app.
 */

#import <Foundation/Foundation.h>

@import UserNotifications;

/**
 * Posted on the main queue when a request reached its final state (sent or failed).
 * userInfo is the public result, see -results.
 */
extern NSString* const APPNotificationHttpDidFinishNotification;

/**
 * iOS can launch the app in the background to deliver a button tap. cordova-ios 8 then
 * connects no scene, so no web view and no plugin instance exist. This object lives
 * outside the plugin: it registers itself at launch, in front of the delegate that is
 * already set (firebasex), handles this plugin's own notifications and hands everything
 * else on unchanged.
 */
@interface APPNotificationHttp : NSObject <UNUserNotificationCenterDelegate, NSURLSessionTaskDelegate>

+ (instancetype) sharedInstance;

/** Requests are stored in this directory. The app uses sharedInstance, unit tests a folder of their own. */
- (instancetype) initWithDirectory:(NSURL*)directory;

/** YES for notifications scheduled by this plugin, never for remote pushes. */
+ (BOOL) isPluginNotification:(UNNotificationRequest*)request;

/**
 * Send the request that belongs to the tapped button. Calls completionHandler exactly once
 * on the main queue: at once if there is nothing to send, otherwise when the first attempt ended.
 */
- (void) handleResponse:(UNNotificationResponse*)response completionHandler:(void (^)(void))completionHandler;

/** Responses that arrived before a plugin instance existed. The plugin takes them over once. */
- (NSArray<UNNotificationResponse*>*) takeEarlyResponses;

/** Stored requests, oldest first, without url, headers and body. */
- (NSArray<NSDictionary*>*) results;

/** Forget finished requests. Pending ones stay. */
- (void) clearResults;

/** Try all pending requests again now. */
- (void) flush;

@end
