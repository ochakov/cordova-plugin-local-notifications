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

/**
 * The options of a notification of this plugin, otherwise nil: what schedule() stored, or what the server put into a
 * push under the key local_notification. Every other push belongs to the next delegate.
 */
+ (NSDictionary*) optionsOf:(UNNotificationRequest*)request;

/** YES if there are options. */
+ (BOOL) isPluginNotification:(UNNotificationRequest*)request;

/** YES if the server has sent it, also after the dialog of the option popup has put it back as a local notification. */
+ (BOOL) isPush:(UNNotificationRequest*)request;

/** What the user has typed, nil for a plain button. */
+ (NSString*) textOf:(UNNotificationResponse*)response;

/**
 * Send the request that belongs to the tapped button. Calls completionHandler exactly once
 * on the main queue: at once if there is nothing to send, otherwise when the first attempt ended.
 */
- (void) handleResponse:(UNNotificationResponse*)response completionHandler:(void (^)(void))completionHandler;

/** The same for a button in the dialog, which has no response of the system. */
- (void) handleAction:(NSString*)action text:(NSString*)text of:(UNNotificationRequest*)request completionHandler:(void (^)(void))completionHandler;

/** Responses that arrived before a plugin instance existed. The plugin takes them over once. */
- (NSArray<UNNotificationResponse*>*) takeEarlyResponses;

/** Stored requests, oldest first, without url, headers and body. */
- (NSArray<NSDictionary*>*) results;

/** Forget finished requests. Pending ones stay. */
- (void) clearResults;

/** Try all pending requests again now. */
- (void) flush;

@end
