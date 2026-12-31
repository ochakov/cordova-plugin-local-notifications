# Tests

Run the JavaScript API tests with `npm test` (Node.js 18 or newer). They check native bridge arguments, callback scope, missing-channel results, unsupported platforms, and input validation.

## Android Integration Test

Install the current plugin in a disposable Cordova Android app and load `android/get-channel.js` from its HTML page after `cordova.js`. The script runs after `deviceready` and logs `GET_CHANNEL_NATIVE_ALL_PASS` when the checks pass. Read the output with `adb logcat -s chromium`.

Run on Android 8 or newer with notification permission granted. It checks that querying a missing channel does not create it, reads current settings, detects a blocked channel, handles a silent channel, and returns `null` after deletion. It creates channels with the `query_test_` prefix in the disposable app.

Then disable notifications for the test app and restart it. The script logs `GET_CHANNEL_NATIVE_PASS app-disabled` if app-level blocking is reported separately from channel blocking. Restore the permission after testing.

The integration script does not test blocked channel groups or the Android 7 fallback. Never run it in a production app.

## Channel Group Integration Test

Load `android/channel-groups.js` in the disposable Cordova app instead of `android/get-channel.js`. On Android 8 or newer it checks group creation, queries, renaming, channel assignment, assigning an existing ungrouped channel without changing importance, preventing channel moves, and cascade deletion. Success logs `CHANNEL_GROUP_NATIVE_ALL_PASS`. It creates and deletes timestamped `group_test_` groups and channels. Group blocking through system settings requires a separate manual test on Android 9 or newer.

## Native Error Callback Integration Test

Load `android/error-callback.js` in the disposable Cordova app with notification permission granted. It deliberately references a missing group to verify the error callback for channel creation and scheduling (with and without the automatic permission check), the success/error callback argument order, and absence of failed notification/channel side effects. It also checks that an invalid alarm type reaches the error callback. Success logs `ERROR_CALLBACK_NATIVE_ALL_PASS`. It also invokes an operation without an error handler; verify the JavaScript console reports `LocalNotification: createChannel failed` and the app stays running.

## Existing Application Compatibility Check

The error-callback change was checked against the unchanged `NotificationPluginPromises` wrappers in the local Abfuhrkalender app. Android and iOS JavaScript bridge calls match plugin 1.2.3 except for plugin/version metadata. Legacy object scopes and denied-permission results remain supported.

A disposable copy of the app builds for Android with only its plugin dependency replaced. On an Android 16 emulator, the app initializes, its original permission and scheduling Promise wrappers resolve, the scheduled notification can be queried and canceled, and a missing channel group reaches the new native error callback.

This does not cover every app workflow or a physical iOS device run. A Promise wrapper that only supplies a success callback remains pending after a native error; the plugin logs the error but cannot reject a Promise it does not own.

## iOS Native Error Probe

`ios/error-callback-probe.m` is a test-only simulator library. It loads the real plugin class from a debug host app and substitutes only the notification center and command delegate. It checks asynchronous two-item scheduling, stopping a batch at its second failed request, updating an existing ID while skipping a missing ID, forwarding authorization errors, and an empty batch. Injected `NSError` values exercise callback behavior deterministically; they are not actual OS failures.

Build with the simulator SDK, ARC, Foundation, UIKit, UserNotifications, and the host Cordova include directory. Load it only into a disposable simulator app with `SIMCTL_CHILD_DYLD_INSERT_LIBRARIES` and `xcrun simctl launch --console`. Success logs `IOS_NATIVE_PROBE_ALL_PASS`. Never include this probe in a distributed app.

The Abfuhrkalender app copy builds for iOS Simulator and initializes on iOS 26.5 with the modified native plugin. The original app source remains unchanged.


The final iOS 26.5 end-to-end check used the unchanged app Promise wrappers and the real notification center: permission check, scheduling, querying, updating, delivery, and cancellation all passed. In a separate controlled-error run, an injected native NSError crossed the real Cordova bridge: the legacy Promise stayed pending, exactly one error was logged, the app remained responsive, and an explicit error callback received the message. Android 16 showed the same behavior for a real missing-channel-group error. An invalid native Android trigger also reaches the error callback instead of escaping the worker thread.


## Promise API

`promises.test.js` exercises every callback-based asynchronous method without callbacks, using asynchronous bridge completions. It verifies resolution, native rejection, validation rejection, normal false/null results, unsupported-platform fallbacks, scheduling options, get() versus get([]), and legacy callback scope/return values.

The Promise API also passed native end-to-end checks in the disposable Abfuhrkalender app copy on Android 16 and iOS 26.5: scheduling, updating, fetching one/all, cancellation, validation rejection, and rejection from a native failure. Android used a genuinely missing channel group; iOS used a controlled NSError injected into addNotificationRequest while leaving the plugin and Cordova bridge real. Existing application callback wrappers remained compatible. Both platform builds succeeded.


## Android Restoration Regression Test

`restore-receiver.test.js` compiles the production `RestoreReceiver` against small Android boundary doubles and runs it on the JVM. It requires a JDK; this test is skipped when `javac` is unavailable. The other JavaScript tests do not require a JDK.

It verifies off-main-thread preference loading and scheduling, one broadcast completion, bulk cleanup before surviving requests are stored, and one channel-settings lookup per channel. Its 1,001-entry backlog case retains future, repeating, overdue displayable, missing-channel, missing-date, and unreadable-settings requests. App-level blocking, channel/group blocking, per-request failures, all three restoration broadcasts, and unrelated/null intents are covered.

Native validation on Android 16 used a disposable app copy with 1,005 persisted requests: 1,001 expired one-time requests on a blocked channel plus future, repeating, overdue enabled, and missing-channel cases. Reinstalling the APK and rebooting the emulator each removed exactly 1,001 requests and retained the four control requests. With app-level notifications disabled, exactly 1,003 expired requests were removed and both future/repeating requests remained. Receiver logs confirmed that preference loading and restoration ran on a worker thread. No ANR or native exception occurred in these runs.

## Version Consistency

`npm test` checks that the versions in `plugin.xml`, JavaScript metadata, the Android `PLUGIN_VERSION` constant, and `package-lock.json` match `package.json`. It also tests synchronization for release and development versions. `npm pack` and `npm publish` run the version check through `prepack` and fail if a version is stale.

Use the npm version lifecycle to prepare a version change without creating a commit or tag:

```sh
npm version 1.2.6 --no-git-tag-version
# Or prepare the next development version:
npm version 1.2.7-dev --no-git-tag-version
```

The `version` script synchronizes the other files from `package.json`. Review and commit all changed files together before creating a release tag. The changelog and release notes are maintained separately. If `package.json` was edited manually, run `node scripts/sync-version.js`. Never change the fixed migration thresholds in `Options.java` just to bump the plugin version.

## Notification Delivery Regressions

`notification-delivery.test.js` checks immediate requests on Android and iOS, the five-second grace period, expired timestamps, future dates, relative and repeating triggers, time spent requesting permission, text-only updates, and invalid channel importance values.

On macOS with Xcode command line tools, `ios-notifications.test.js` compiles the production date/time option code and the production notification delegate methods against Apple's Foundation and UserNotifications frameworks. It checks real native trigger dates, immediate requests, subsecond scheduling, dates that become due before native submission, and repeating calendar behavior. Notification wrappers and a second delegate simulate local, foreign, and push requests to check ownership, presentation flags, events, and exactly one completion, including missing optional delegate methods. The unrelated iOS-only location method is replaced by a failing stub for the macOS probe; location delivery is not exercised. Other platforms skip this native probe.

These are native logic checks, not a device UI test of banners, sound, permission dialogs, or another specific push plugin.

## Requests From Action Buttons

These tests cover the `http` option and notifications that the server sends. They run with `npm test`:

| File | What it runs | Needs |
|---|---|---|
| `http-option.test.js` | the JavaScript API: validation before anything is scheduled, the string that native code gets, dates of another frame, no token in the log, results and the `http` event | Node.js |
| `android-http-action.test.js` | `HttpAction`, `HttpActionSender` and `HttpActionWorker` on the JVM against a local HTTP server, with small doubles for Android and WorkManager | a JDK and the sources of an Android platform (`sdkmanager "sources;android-36"`), otherwise skipped |
| `android-push.test.js` | both classes of the plugin in the folder `push` on the JVM: which messages it takes, what goes on to firebasex, no token in the log | the same as `android-http-action.test.js` |
| `ios-http-action.test.js` | `APPNotificationHttp`, compiled for macOS, against a local HTTP server: answers, retries, redirects, background uploads, expiry, a server that is down, a store that cannot be read yet, foreign notifications, pushes with and without `local_notification`, requests that can never be sent | macOS with the Xcode command line tools, otherwise skipped |
| `ios-notifications.test.js` | the delegate methods of `APPLocalNotification`: a push of the server gets a banner and fires the events of this plugin, every other push goes to firebasex; who is the first delegate at the launch of the app; which taps open the dialog of the option `popup`, and what its answers do | the same |

A skipped test is not a passed test: look for `skipped 0` at the end of the output.

### In-App Tests

`in-app/` tests the plugin inside a real app, in the page of its real web client, by tapping the buttons of real notifications. It contains a test-only plugin (`cordova-plugin-local-notification-tests`) with the JavaScript tests, a mock server, and a driver for each platform. **Never add the test plugin to an app that you distribute.** It does nothing until a driver starts the app.

Build the test app. This makes a throwaway copy of the project, adds this version of the plugin and the test plugin to the copy, switches off Firebase Analytics and Crashlytics there, and prints the path of the app. If the project has `cordova-plugin-firebasex-messaging`, it also adds the plugin in the folder `push`, and lets every app send FCM messages to the test app, which otherwise only Google Play services may do:

```sh
zsh tests/in-app/make-app.sh <project> <directory> android          # debug build
zsh tests/in-app/make-app.sh <project> <directory> android-release  # R8 build, signed with the debug key
zsh tests/in-app/make-app.sh <project> <directory> ios              # simulator build
```

Run it on an emulator or a phone, or on a booted simulator. The tests cancel all notifications of the app. On an emulator with the Play Store switch the store off first, with `adb shell pm disable-user --user 0 com.android.vending`: in the first minutes it updates Google's apps, and that can fill the storage in the middle of a test. On a new simulator run `--only test1ApiInsideTheRunningClient` first, because it taps "Allow", and then restart the simulator. Without this iOS 27.2 can reject every notification with "Source is not authorized", although the user has allowed them. That is not caused by the app.

```sh
node tests/in-app/run-android.js --serial emulator-5554 --app <apk> --out <directory>
node tests/in-app/run-ios.js --udid <simulator> --app <app> --out <directory>
```

The defaults are for the Patrol-IT app. For another app pass `--package` (Android) or `--bundle` (iOS), `--host` (the host of the page) and `--ready` (a CSS selector that exists once the client runs). `--only <test>` runs a single test and can be repeated. The mock server uses the ports 8787 and 8788.

| Android | iOS | What it proves |
|---|---|---|
| `api` | `test1ApiInsideTheRunningClient` | the JavaScript tests of `in-app/www/tests.js` pass inside the client |
| `background` | `test2ButtonWhileTheAppIsInTheBackground` | the button sends and the app stays in the background, also after `update()`; the page gets its events |
| `killed` | `test3ButtonAfterTheAppWasTerminated` | the button sends after the system ended the process, the next start knows the result and does not send again |
| `scheduled` | (all of them) | the notification comes and its button works although the process ended before it was due |
| `series` | `testPopup8NextQuestionWithTheSameId` | while a question is on the screen the app schedules the next one with the same `id`: every answer goes to its own question, and the next one still comes. On Android after a button, the window of the option `popup`, swiping it away and a typed text, on iOS after the dialog |
| `repeating` | | a repeating notification keeps its buttons after a typed answer, its last repetition comes although the user reacted to the one before, and after that nothing stays stored |
| `opens` | `test4OpeningButtonAfterTheAppWasTerminated` | a button with `launch: true` sends and opens the app at once, also if the server is slow; JavaScript gets the event of the button and the result |
| `text` | `test5TextInputAfterTheAppWasTerminated` | the text of an input action is sent |
| `textOfOldButton` | | the same if the app has changed the action group since the notification was shown |
| `textThenNew` | | a new notification with the same `id`, right after the user typed an answer, stays |
| `offline` | `test6ServerIsBackLater` | without a network (Android) or a server (iOS) the request waits and is then sent once |
| `retry` | | a 503 is tried again with the same request id |
| `interrupted` | | stopped by the user ("Force stop") while it sends, the app rests until its next start and then sends the same request again |
| `closed` | `test7ButtonAfterTheUserSwipedTheAppAway` | the button works after the user closed the app |
| `restricted` | | the button works with the battery setting "Restricted" |
| `locked` | | the button works on the lock screen, and the device stays locked |
| `needsAuth` | | with `needsAuth: true` nothing is sent before the device was unlocked, also before Android 12 |
| `push` | `testPush1AfterTheAppWasTerminated` | a message of the server shows the notification although the app is not running, and its button sends |
| `pushOpens` | `testPush2OpeningButtonAfterTheAppWasTerminated` | the same with a button that opens the app; JavaScript gets the event of the button and the result |
| `pushOnlyOpens` | `testPush7ButtonThatOnlyOpensTheApp` | a button that is missing in `http.actions` opens the app and sends nothing |
| `pushClosed` | `testPush3AfterTheUserSwipedTheAppAway` | the same after the user closed the app; on iOS with a push as Apple gets it without FCM |
| `pushWhileOpen` | `testPush4WhileTheAppIsOpen` | the notification also shows while the app is open, and firebasex does not get the message |
| `pushCancel` | `testPush5Cancel` | `get()` and `cancel()` work for a notification of the server |
| `pushOrdinary` | `testPush6OrdinaryPushIsUntouched` | every other push goes to firebasex as before |
| `pushReplaces` | | the server asks again with the `id` of a question that the app had scheduled: one notification, and the answer is the one to the server's question |
| `pushInvalidUrl` | | an url that cannot work fails at once, and it does not get into the log or into JavaScript |
| `popup` | `testPopup1AfterTheAppWasTerminated` | with `popup: true` a tap on the notification shows title, text and buttons although the app is not running, on Android without starting it; a button sends and removes the notification |
| `popupOpens` | | a button with `launch: true` opens the app from this window |
| `popupClosed` | `testPopup3CloseAndOpenAgain` | closing the window without an answer sends nothing, and the notification opens it again; on iOS also after the app was ended with the open dialog |
| `popupText` | `testPopup4TextInput` | the text of an input action is sent, but not an empty one; on Android it is still there after the user changed the font size of the phone |
| `popupFollows` | `testPopup2AnswerInTheNotificationCenter`, `testPopup5AnotherQuestion` | the open window shows a newer question, and closes when the notification itself was answered |
| `popupOtherButtons` | | the open window shows other buttons if the app asks again with them, also if it has removed the first ones or only changed a title; an `androidColor` with transparency does no harm |
| `popupWithoutButtons` | `testPopup6WithoutButtons` | if the app has removed the buttons, a tap opens the app as usual |
| | `testPopup7Cancel` | `cancel()` closes the dialog |
| | `testPopup9AnotherNotificationWithoutButtons` | a notification without buttons with the same `id` closes the dialog, and JavaScript gets no event |
| `popupLocked` | | the window works on the lock screen, and the device stays locked. Until Android 9 the system asks for the PIN first, also in the next two tests |
| `popupLockedOpens` | | a button with `launch: true` sends from there at once, and the app opens after the PIN |
| `popupNeedsAuth` | | a button with `needsAuth: true` sends from there only after the PIN |
| `pushStopped` | | after "Force stop" Android delivers nothing |

Every Android test also fails if the token of the request shows up in the log of the phone. A failed Android test leaves a screenshot in `--out`, iOS leaves `xcodebuild.log`; both leave `server-log.json` with everything that the server got. An entry `earlier` in it is a request of a test before: the app ended while the request was running, so it came again. To add a JavaScript test, add a function to `apiTests` in `in-app/www/tests.js`; it runs on both platforms without a change of the drivers.

In these tests the drivers hand the push to the app on the device. Two more tests wait for one that really comes from Google or Apple. They only run by name, print the request, and somebody who has the credentials sends it within 10 minutes:

```sh
node tests/in-app/run-android.js --serial <device> --app <apk> --only pushReal
node tests/in-app/run-ios.js --udid <simulator> --app <app> --only testRealPush
```

For an app without `cordova-plugin-firebasex-messaging` name the tests to run with `--only`: the push tests fail there.

Not covered: a real iPhone (a simulator does not suspend and end apps the way a phone does), a tap after iOS started the app for a location event, the battery savers of phone manufacturers, and clients that are logged in.
