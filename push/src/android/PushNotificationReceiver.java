/*
 * Apache 2.0 License
 *
 * Shows notifications that the server sends as an FCM data message.
 */
package de.appplant.cordova.plugin.localnotification.push;

import android.content.Context;
import android.os.Bundle;
import android.util.Log;

import com.google.firebase.messaging.RemoteMessage;

import org.apache.cordova.firebasex.FirebasePluginMessageReceiver;
import org.json.JSONException;
import org.json.JSONObject;

import java.util.Iterator;

import de.appplant.cordova.plugin.localnotification.LocalNotificationRequest;

/**
 * Takes the messages with the key local_notification, a JSON object like the options of schedule(). It is registered
 * by the constructor of the super class. Every other message goes its usual way through cordova-plugin-firebasex-messaging.
 */
public class PushNotificationReceiver extends FirebasePluginMessageReceiver {

    private static final String TAG = "PushNotificationReceiver";

    private final Context context;

    PushNotificationReceiver(Context context) {
        this.context = context;
    }

    /** @return true if the message is dealt with. */
    @Override
    public boolean onMessageReceived(RemoteMessage message) {
        String json = message.getData().get("local_notification");
        if (json == null) return false;

        JSONObject options;
        try {
            options = new JSONObject(json);
            if (!(options.get("id") instanceof Integer)) throw new JSONException("id is not a number");
            // What schedule() does in JavaScript: null counts as missing, and custom data is stored as JSON text
            for (Iterator<String> keys = options.keys(); keys.hasNext(); ) {
                if (options.isNull(keys.next())) keys.remove();
            }
            Object data = options.opt("data");
            if (data != null) options.put("data", data instanceof String ? JSONObject.quote((String) data) : data.toString());
        } catch (JSONException e) {
            // Without the exception: its text contains the message, which may contain a token
            Log.e(TAG, "No valid local_notification in message " + message.getMessageId());
            return false;
        }

        try {
            LocalNotificationRequest.showNow(context, options);
            Log.d(TAG, "Message " + message.getMessageId() + " shown as notification " + options.optInt("id"));
        } catch (JSONException | RuntimeException e) {
            Log.e(TAG, "Could not show message " + message.getMessageId(), e);
        }
        return true;
    }

    @Override
    public boolean sendMessage(Bundle bundle) {
        return false;
    }
}
