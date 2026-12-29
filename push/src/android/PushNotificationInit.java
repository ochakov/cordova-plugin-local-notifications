/*
 * Apache 2.0 License
 *
 * Shows notifications that the server sends as an FCM data message.
 */
package de.appplant.cordova.plugin.localnotification.push;

import android.content.ContentProvider;
import android.content.ContentValues;
import android.database.Cursor;
import android.net.Uri;

/**
 * Registers the receiver at the start of the process. A message can start it without an activity, so without any
 * Cordova plugin. The authority of this provider also tells canReceivePush() that this plugin is installed.
 */
public class PushNotificationInit extends ContentProvider {

    @Override
    public boolean onCreate() {
        new PushNotificationReceiver(getContext().getApplicationContext());
        return true;
    }

    @Override public Cursor query(Uri uri, String[] projection, String selection, String[] args, String order) { return null; }
    @Override public String getType(Uri uri) { return null; }
    @Override public Uri insert(Uri uri, ContentValues values) { return null; }
    @Override public int delete(Uri uri, String selection, String[] args) { return 0; }
    @Override public int update(Uri uri, ContentValues values, String selection, String[] args) { return 0; }
}
