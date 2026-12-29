/*
 * Apache 2.0 License
 *
 * Handles notification buttons that send a request without opening the app.
 */
package de.appplant.cordova.plugin.localnotification.receiver;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.os.Handler;
import android.os.Looper;
import android.util.Log;

import de.appplant.cordova.plugin.localnotification.LocalNotificationRequest;
import de.appplant.cordova.plugin.localnotification.action.Action;

/**
 * Used instead of ClickActivity for buttons with an http request and launch: false.
 * A broadcast opens no window, leaves the running app alone and works on the lock screen.
 */
public class ActionReceiver extends BroadcastReceiver {

    private static final String TAG = "ActionReceiver";

    // Action.handleClick() removes a notification with a text input after 500 ms
    private static final long KEEP_ALIVE_MS = 1000;

    @Override
    public void onReceive(Context context, Intent intent) {
        int notificationId = intent.getIntExtra(LocalNotificationRequest.EXTRA_ID, -1);
        String actionId = intent.getStringExtra(Action.EXTRA_ID);
        LocalNotificationRequest notification =
            LocalNotificationRequest.getFromSharedPreferences(context.getApplicationContext(), notificationId);

        if (notification == null || actionId == null) {
            Log.w(TAG, "Notification data not found, id=" + notificationId);
            return;
        }

        PendingResult result = goAsync();
        try {
            notification.handleActionClick(intent, actionId);
        } finally {
            new Handler(Looper.getMainLooper()).postDelayed(result::finish, KEEP_ALIVE_MS);
        }
    }
}
