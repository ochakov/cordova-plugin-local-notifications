const assert = require('node:assert/strict');
const { test } = require('node:test');
const { missing, run } = require('./jvm');

// Runs both classes of the plugin in the folder push on the JVM. The doubles have the signatures of Android, of
// firebase-messaging and of cordova-plugin-firebasex-messaging.
const doubles = [
    ['android/content/Context.java', `package android.content; public class Context {final Context app; public Context(Context app){this.app=app;}
public Context getApplicationContext(){return app;}}`],
    ['android/content/ContentValues.java', 'package android.content; public class ContentValues {}'],
    ['android/database/Cursor.java', 'package android.database; public interface Cursor {}'],
    ['android/net/Uri.java', 'package android.net; public class Uri {}'],
    ['android/os/Bundle.java', 'package android.os; public class Bundle {}'],
    ['android/content/ContentProvider.java', `package android.content; import android.net.Uri; import android.database.Cursor;
public abstract class ContentProvider {public Context context; public final Context getContext(){return context;} public abstract boolean onCreate();
public abstract Cursor query(Uri u,String[] p,String s,String[] a,String o); public abstract String getType(Uri u); public abstract Uri insert(Uri u,ContentValues v);
public abstract int delete(Uri u,String s,String[] a); public abstract int update(Uri u,ContentValues v,String s,String[] a);}`],
    ['com/google/firebase/messaging/RemoteMessage.java', `package com.google.firebase.messaging; import java.util.*;
public class RemoteMessage {final Map<String,String> data; public RemoteMessage(Map<String,String> d){data=d;}
public Map<String,String> getData(){return data;} public String getMessageId(){return "message-1";}}`],
    ['org/apache/cordova/firebasex/FirebasePluginMessageReceiver.java', `package org.apache.cordova.firebasex; import java.util.*;
public abstract class FirebasePluginMessageReceiver {public static final List<FirebasePluginMessageReceiver> receivers=new ArrayList<>();
public FirebasePluginMessageReceiver(){receivers.add(this);} public abstract boolean onMessageReceived(com.google.firebase.messaging.RemoteMessage m);
public abstract boolean sendMessage(android.os.Bundle b);}`],
    ['de/appplant/cordova/plugin/localnotification/LocalNotificationRequest.java', `package de.appplant.cordova.plugin.localnotification;
import android.content.Context; import org.json.*; public class LocalNotificationRequest {public static Context context; public static JSONObject shown; public static RuntimeException failure;
public static void showNow(Context c,JSONObject o) throws JSONException {if(failure!=null)throw failure;context=c;shown=o;}}`],
    ['PushTest.java', `
import android.content.Context; import android.util.Log; import com.google.firebase.messaging.RemoteMessage; import java.util.*;
import de.appplant.cordova.plugin.localnotification.LocalNotificationRequest; import de.appplant.cordova.plugin.localnotification.push.PushNotificationInit;
import org.apache.cordova.firebasex.FirebasePluginMessageReceiver;

public class PushTest {
    static void check(boolean ok, String message) { if (!ok) throw new AssertionError(message); }

    /** What the messaging plugin does with a message. */
    static boolean receive(String key, String value) {
        LocalNotificationRequest.shown = null;
        Map<String, String> data = new HashMap<>();
        data.put(key, value);
        return FirebasePluginMessageReceiver.receivers.get(0).onMessageReceived(new RemoteMessage(data));
    }

    public static void main(String[] args) {
        Context app = new Context(null);
        PushNotificationInit init = new PushNotificationInit();
        init.context = new Context(app);
        check(init.onCreate() && FirebasePluginMessageReceiver.receivers.size() == 1, "registered once at the start of the process");

        check(receive("local_notification", "{\\"id\\":101,\\"actions\\":\\"ARE_YOU_OK\\",\\"http\\":{\\"headers\\":{\\"Authorization\\":\\"Bearer secret\\"}}}"), "handled");
        check(LocalNotificationRequest.shown.optInt("id") == 101 && LocalNotificationRequest.shown.optJSONObject("http") != null, "options");
        check(LocalNotificationRequest.context == app, "the application context, a message has no activity");

        check(!receive("hello", "world") && LocalNotificationRequest.shown == null, "an ordinary message goes its usual way");
        for (String invalid : new String[] {"", "[]", "null", "{\\"id\\":101,\\"token\\":\\"secret", "{\\"token\\":\\"secret\\"}", "{\\"id\\":\\"101\\"}", "{\\"id\\":null}"})
            check(!receive("local_notification", invalid) && LocalNotificationRequest.shown == null, "goes its usual way: " + invalid);

        // What schedule() does in JavaScript
        check(receive("local_notification", "{\\"id\\":101,\\"title\\":null,\\"data\\":null,\\"silent\\":false}"), "handled");
        check(LocalNotificationRequest.shown.toString().equals("{\\"id\\":101,\\"silent\\":false}"), "null counts as missing: " + LocalNotificationRequest.shown);
        for (String custom : new String[] {"\\"plain text\\"", "{\\"a\\":[1,null]}", "[1]", "5", "true"}) {
            check(receive("local_notification", "{\\"id\\":101,\\"data\\":" + custom + "}"), "handled");
            check(custom.equals(LocalNotificationRequest.shown.opt("data")), "custom data is JSON text: " + LocalNotificationRequest.shown);
        }

        LocalNotificationRequest.failure = new IllegalArgumentException("no such channel group");
        check(receive("local_notification", "{\\"id\\":101}"), "a notification that Android rejects must not end the process");
        check(Log.all.toString().contains("message-1") && Log.all.toString().contains("no such channel group"), "log: " + Log.all);
        check(!Log.all.toString().contains("secret"), "token in the log: " + Log.all);
        check(!FirebasePluginMessageReceiver.receivers.get(0).sendMessage(null), "taps on other notifications are not ours");
        System.out.println("PUSH_ALL_PASS");
    }
}`]
];

test('Android push: shows the messages of the server and leaves all others alone', { skip: missing }, () => {
    const files = ['PushNotificationInit', 'PushNotificationReceiver'].map(name => `push/src/android/${name}.java`);
    assert.match(run(doubles, files, 'PushTest'), /PUSH_ALL_PASS/);
});
