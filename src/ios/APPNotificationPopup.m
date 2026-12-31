/*
 * Apache 2.0 License
 *
 * Shows a notification and its buttons in a dialog.
 */

#import "APPNotificationPopup.h"
#import "APPNotificationOptions.h"
#import "UNNotificationRequest+APPLocalNotification.h"

/** The dialog has a window of its own. It rotates like the web view behind it and leaves the status bar as it is. */
@interface APPNotificationPopupController : UIViewController
@property UIViewController* original;
@end

@implementation APPNotificationPopupController
- (void) viewDidLoad
{
    [super viewDidLoad];
    // Since iOS 26 the dialog takes on the color behind it, and the text would be hard to read above a colored start screen
    if (@available(iOS 13, *)) self.view.backgroundColor = [UIColor.systemBackgroundColor colorWithAlphaComponent:0.7];
}
- (UIInterfaceOrientationMask) supportedInterfaceOrientations { return self.original.supportedInterfaceOrientations; }
- (UIStatusBarStyle) preferredStatusBarStyle { return self.original.preferredStatusBarStyle; }
- (BOOL) prefersStatusBarHidden { return self.original.prefersStatusBarHidden; }
@end

@interface APPNotificationPopup () <UITextFieldDelegate>
@end

@implementation APPNotificationPopup {
    UNNotification* _notification;
    NSArray<UNNotificationAction*>* _actions;
    UIViewController* _controller;
    APPNotificationPopupAnswer _onAnswer;
    BOOL _isListed;       // the notification is in the Notification Center
    UIWindow* _window;    // nil until the app is active
    UIAlertController* _alert;
}

static APPNotificationPopup* current;

static NSString* textOrNil(NSString* text) { return text.length ? text : nil; }

/** The word of the system in the language of the phone. If that fails, in the language of the app or in English. */
static NSString* closeTitle(void)
{
    NSBundle* system = [NSBundle bundleForClass:UIApplication.class];
    NSString* language = [NSBundle preferredLocalizationsFromArray:system.localizations forPreferences:NSLocale.preferredLanguages].firstObject;
    NSString* path = [system pathForResource:language ofType:@"lproj"];
    return [(path ? [NSBundle bundleWithPath:path] : system) localizedStringForKey:@"Close" value:nil table:nil];
}

#pragma mark - Public

+ (void) show:(UNNotification*)notification above:(UIViewController*)controller onAnswer:(APPNotificationPopupAnswer)onAnswer
{
    [self show:notification above:controller isTapped:YES onAnswer:onAnswer];
}

+ (void) show:(UNNotification*)notification above:(UIViewController*)controller isTapped:(BOOL)isTapped
     onAnswer:(APPNotificationPopupAnswer)onAnswer
{
    UNNotificationRequest* request = notification.request;
    [UNUserNotificationCenter.currentNotificationCenter getNotificationCategoriesWithCompletionHandler:^(NSSet<UNNotificationCategory*>* categories) {
        NSArray* actions;
        for (UNNotificationCategory* category in categories) {
            if ([category.identifier isEqual:request.content.categoryIdentifier]) actions = category.actions;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            // The dialog to update was closed in the meantime
            if (!isTapped && ![self isOpen:request.options.id]) return;
            [current close];
            if (!actions.count) {
                if (isTapped) onAnswer(request, UNNotificationDefaultActionIdentifier, nil);
                return;
            }
            current = [[self alloc] init];
            current->_notification = notification;
            current->_actions = actions;
            current->_controller = controller;
            current->_isListed = !isTapped;    // iOS removes it with the tap
            current->_onAnswer = onAnswer;
            [current open];
        });
    }];
}

+ (BOOL) isOpen:(NSNumber*)notificationId
{
    return current && [current->_notification.request.options.id isEqual:notificationId];
}

+ (void) update:(UNNotification*)notification
{
    APPNotificationOptions* options = notification.request.options;
    if (![self isOpen:options.id]) return;
    if (options.popup) [self show:notification above:current->_controller isTapped:NO onAnswer:current->_onAnswer];
    else [current close];
}

+ (void) close:(NSNumber*)notificationId
{
    dispatch_async(dispatch_get_main_queue(), ^{ if (!notificationId || [self isOpen:notificationId]) [current close]; });
}

#pragma mark - Life cycle

- (void) open
{
    NSNotificationCenter* center = NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(applicationDidBecomeActive) name:UIApplicationDidBecomeActiveNotification object:nil];
    // The user may leave before the dialog is there
    [center addObserver:self selector:@selector(follow) name:UIApplicationDidEnterBackgroundNotification object:nil];
    if (UIApplication.sharedApplication.applicationState == UIApplicationStateActive) [self applicationDidBecomeActive];
}

- (void) applicationDidBecomeActive
{
    // First the notification, so that it is back even if the app ends soon: iOS asks the main thread whether to list it,
    // and creating the dialog keeps that busy
    [self follow];
    if (!_window) [self present];
}

- (void) present
{
    APPNotificationPopupController* root = [[APPNotificationPopupController alloc] init];
    root.original = _controller;

    if (@available(iOS 13, *)) {
        for (UIScene* scene in UIApplication.sharedApplication.connectedScenes) {
            if ([scene.session.role isEqual:UIWindowSceneSessionRoleApplication]) _window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene*)scene];
        }
    } else {
        _window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    }
    _window.windowLevel = UIWindowLevelAlert;
    _window.rootViewController = root;
    [_window makeKeyAndVisible];

    _alert = [self createAlert];
    [root presentViewController:_alert animated:YES completion:^{
        for (UITextField* field in self->_alert.textFields) field.enabled = YES;
    }];
}

- (void) close
{
    if (current != self) return;
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [_window.rootViewController dismissViewControllerAnimated:NO completion:nil];
    _alert = nil;
    _window.hidden = YES;
    _window = nil;
    [_controller.view.window makeKeyWindow];
    // At the end, because it can be the last reference to self
    current = nil;
}

/** Another notification with the same id may have arrived while the app was not open. If not, the tapped one goes back. */
- (void) follow
{
    UNNotification* shown = _notification;
    BOOL wasListed = _isListed;
    _isListed = YES;
    [UNUserNotificationCenter.currentNotificationCenter getDeliveredNotificationsWithCompletionHandler:^(NSArray<UNNotification*>* notifications) {
        UNNotification* latest = shown;
        for (UNNotification* notification in notifications) {
            UNNotificationRequest* request = notification.request;
            if (request.isRestored || ![request.options.id isEqual:shown.request.options.id]) continue;
            if ([notification.date compare:latest.date] == NSOrderedDescending) latest = notification;
        }
        if (latest != shown) {
            dispatch_async(dispatch_get_main_queue(), ^{ if (current == self) [APPNotificationPopup update:latest]; });
        } else if (!wasListed) {
            [self restoreNotification];
        }
    }];
}

/** Put the notification back into the Notification Center. See willPresentNotification of the plugin for how it is shown. Any thread. */
- (void) restoreNotification
{
    // Older versions only show a new notification together with a banner
    if (@available(iOS 14, *)) {
        UNUserNotificationCenter* center = UNUserNotificationCenter.currentNotificationCenter;
        NSString* identifier = _notification.request.identifier;
        UNMutableNotificationContent* content = [_notification.request.content mutableCopy];
        NSMutableDictionary* userInfo = [content.userInfo mutableCopy];
        userInfo[@"isRestored"] = @YES;
        content.userInfo = userInfo;
        content.sound = nil;
        content.badge = nil;
        content.attachments = @[];    // their files belong to the system by now
        [center getPendingNotificationRequestsWithCompletionHandler:^(NSArray<UNNotificationRequest*>* requests) {
            // It would replace the next repetition, or what JavaScript has scheduled with this id
            for (UNNotificationRequest* request in requests) if ([request.identifier isEqual:identifier]) return;
            [center addNotificationRequest:[UNNotificationRequest requestWithIdentifier:identifier content:content trigger:nil]
                     withCompletionHandler:^(NSError* error) { if (error) NSLog(@"LocalNotification: could not restore the notification: %@", error); }];
        }];
    }
}

#pragma mark - Dialog

- (UIAlertController*) createAlert
{
    UNNotificationContent* content = _notification.request.content;
    UIAlertController* alert = [UIAlertController alertControllerWithTitle:textOrNil(content.title) message:textOrNil(content.body)
                                                            preferredStyle:UIAlertControllerStyleAlert];

    for (UNNotificationAction* action in _actions) {
        UITextField* field;

        if ([action isKindOfClass:UNTextInputNotificationAction.class]) {
            [alert addTextFieldWithConfigurationHandler:nil];
            field = alert.textFields.lastObject;
            field.placeholder = ((UNTextInputNotificationAction*)action).textInputPlaceholder;
            field.returnKeyType = UIReturnKeySend;
            field.delegate = self;
            field.tag = alert.actions.count;    // index of its button
            [field addTarget:self action:@selector(textDidChange:) forControlEvents:UIControlEventEditingChanged];
            // An enabled field opens the keyboard together with the dialog, also for those who want another button
            field.enabled = NO;
        }

        BOOL isDestructive = (action.options & UNNotificationActionOptionDestructive) != 0;
        UIAlertAction* button = [UIAlertAction actionWithTitle:action.title
                                                         style:isDestructive ? UIAlertActionStyleDestructive : UIAlertActionStyleDefault
                                                       handler:^(UIAlertAction* tapped) { [self answer:action text:field.text]; }];
        button.enabled = !field;
        [alert addAction:button];
    }

    // Without an answer. The notification stays in the Notification Center
    [alert addAction:[UIAlertAction actionWithTitle:closeTitle() style:UIAlertActionStyleCancel handler:^(UIAlertAction* tapped) { [self close]; }]];
    return alert;
}

- (void) textDidChange:(UITextField*)field
{
    _alert.actions[field.tag].enabled = field.hasText;
}

- (BOOL) textFieldShouldReturn:(UITextField*)field
{
    if (field.hasText) [self answer:_actions[field.tag] text:field.text];
    return NO;
}

- (void) answer:(UNNotificationAction*)action text:(NSString*)text
{
    // Closed in the meantime, for example by another question
    if (current != self) return;
    UNNotificationRequest* request = _notification.request;
    APPNotificationPopupAnswer onAnswer = _onAnswer;
    [self close];
    [UNUserNotificationCenter.currentNotificationCenter removeDeliveredNotificationsWithIdentifiers:@[request.identifier]];
    onAnswer(request, action.identifier, text);
}

@end
