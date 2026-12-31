/*
 * Apache 2.0 License
 *
 * Shows a notification and its buttons in a dialog.
 */

#import <UIKit/UIKit.h>

@import UserNotifications;

/** What the user has chosen. text is nil if there was nothing to type. */
typedef void (^APPNotificationPopupAnswer)(UNNotificationRequest* request, NSString* action, NSString* text);

/**
 * Opens when the user taps a notification with the option popup. iOS opens the app with every tap, so the dialog
 * appears there, in front of everything and before the page has loaded.
 *
 * iOS removes a notification when it is tapped. This one comes back without a sound as soon as the app is active, and
 * stays until the dialog has an answer, so nothing is lost if the user closes the dialog, leaves the app or iOS ends it.
 * Only if the next notification is already scheduled under the same id it does not come back, because it would replace that one.
 *
 * There is one dialog at a time. Call these methods on the main thread, close: also works on any other.
 */
@interface APPNotificationPopup : NSObject

/**
 * Show title, text and buttons of this notification, as soon as the app is active. Replaces another dialog.
 * @param controller The view controller of the web view.
 * @param onAnswer   Called on the main thread after the user has tapped a button. If the notification has no buttons
 *                   there is no dialog, and the action is UNNotificationDefaultActionIdentifier.
 */
+ (void) show:(UNNotification*)notification above:(UIViewController*)controller onAnswer:(APPNotificationPopupAnswer)onAnswer;

/** If the dialog shows a notification with this id. */
+ (BOOL) isOpen:(NSNumber*)notificationId;

/** A notification has arrived. If it replaces the one in the dialog, the dialog has to follow. */
+ (void) update:(UNNotification*)notification;

/** The notification was removed, or answered in the Notification Center. nil closes any dialog. */
+ (void) close:(NSNumber*)notificationId;

@end
