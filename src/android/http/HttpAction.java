/*
 * Apache 2.0 License
 *
 * Sends the answer of a notification button to a server without opening the app.
 */
package de.appplant.cordova.plugin.localnotification.http;

import android.content.Context;
import android.content.SharedPreferences;
import android.os.Build;
import android.util.Log;

import androidx.work.BackoffPolicy;
import androidx.work.Constraints;
import androidx.work.Data;
import androidx.work.ExistingWorkPolicy;
import androidx.work.NetworkType;
import androidx.work.OneTimeWorkRequest;
import androidx.work.OutOfQuotaPolicy;
import androidx.work.WorkManager;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.UUID;
import java.util.concurrent.TimeUnit;

import de.appplant.cordova.plugin.localnotification.Options;

/**
 * Stores the request of a tapped button and lets WorkManager send it. The request
 * survives the end of the process and a reboot, and waits for a network.
 */
public final class HttpAction {

    private static final String TAG = "HttpAction";

    // A file of its own: Manager reads every key of the notification file as a notification id
    private static final String PREFERENCES = "LocalNotificationHttp";

    static final String KEY_REQUEST_ID = "requestId";

    private static final long DEFAULT_LIFETIME_MS = TimeUnit.HOURS.toMillis(24);
    private static final int MAX_ENTRIES = 100;

    // Needed to send, but nobody else's business. May contain a token.
    private static final String[] PRIVATE_KEYS = {"url", "method", "headers", "body", "text"};

    private HttpAction() {}

    /** If tapping this button sends a request. */
    public static boolean isSending(Options options, String actionId) {
        JSONObject http = options.getHttp();
        if (http == null) return false;

        JSONArray actions = http.optJSONArray("actions");
        if (actions == null) return true;
        for (int i = 0; i < actions.length(); i++) {
            if (actionId.equals(actions.optString(i))) return true;
        }
        return false;
    }

    /** Store and enqueue the request that belongs to the tapped button, if there is one. */
    public static void send(Context context, Options options, String actionId, String text) {
        if (!isSending(options, actionId)) return;

        try {
            JSONObject http = options.getHttp();
            long now = System.currentTimeMillis();
            String requestId = UUID.randomUUID().toString();
            JSONObject entry = new JSONObject()
                .put("requestId", requestId)
                .put("notification", options.getId())
                .put("action", actionId)
                .put("tappedAt", now)
                .put("expiresAt", http.optLong("expiresAt", now + DEFAULT_LIFETIME_MS))
                .put("state", "pending")
                .put("attempts", 0)
                .put("url", http.optString("url"))
                .put("method", http.isNull("method") ? "POST" : http.optString("method"))
                .put("headers", http.optJSONObject("headers"))
                .put("body", http.opt("body"))
                .put("text", text);
            trim(context);
            store(context, entry);
            enqueue(context, requestId);
            Log.d(TAG, actionId + " tapped, request " + requestId);
        } catch (JSONException e) {
            Log.e(TAG, "Could not store the request of action " + actionId, e);
        }
    }

    /** For the start of the app: a process that ended right after a tap may have stored a request without its work. */
    public static void enqueuePending(Context context) {
        for (JSONObject entry : getEntries(context)) {
            if ("pending".equals(entry.optString("state"))) enqueue(context, entry.optString("requestId"));
        }
    }

    private static void enqueue(Context context, String requestId) {
        OneTimeWorkRequest.Builder work = new OneTimeWorkRequest.Builder(HttpActionWorker.class)
            .setInputData(new Data.Builder().putString(KEY_REQUEST_ID, requestId).build())
            .setConstraints(new Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
            // 10 s, 20 s, 30 s … between the attempts
            .setBackoffCriteria(BackoffPolicy.LINEAR, 10, TimeUnit.SECONDS);

        // Below Android 12 expedited work is a foreground service with a notification of its own
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            work.setExpedited(OutOfQuotaPolicy.RUN_AS_NON_EXPEDITED_WORK_REQUEST);
        }

        WorkManager.getInstance(context)
            .enqueueUniqueWork("LocalNotificationHttp-" + requestId, ExistingWorkPolicy.KEEP, work.build());
    }

    /** Stored requests, oldest first, without url, headers and body. */
    public static JSONArray getResults(Context context) {
        JSONArray results = new JSONArray();
        for (JSONObject entry : getEntries(context)) results.put(toResult(entry));
        return results;
    }

    /** Forget finished requests. Pending ones stay. */
    public static void clearResults(Context context) {
        SharedPreferences.Editor editor = getPreferences(context).edit();
        for (JSONObject entry : getEntries(context)) {
            if (!"pending".equals(entry.optString("state"))) editor.remove(entry.optString("requestId"));
        }
        editor.apply();
    }

    /** What JavaScript may see of a request. */
    static JSONObject toResult(JSONObject entry) {
        try {
            JSONObject result = new JSONObject(entry.toString());
            for (String key : PRIVATE_KEYS) result.remove(key);
            return result;
        } catch (JSONException e) {
            throw new IllegalStateException(e);
        }
    }

    static JSONObject get(Context context, String requestId) {
        String json = getPreferences(context).getString(requestId, null);
        try {
            return json == null ? null : new JSONObject(json);
        } catch (JSONException e) {
            Log.e(TAG, "Could not read request " + requestId, e);
            return null;
        }
    }

    /** Written at once, because the process can end right after a tap. */
    static void store(Context context, JSONObject entry) {
        getPreferences(context).edit().putString(entry.optString("requestId"), entry.toString()).commit();
    }

    /** Make room for a new entry, the oldest finished ones go first. */
    private static void trim(Context context) {
        List<JSONObject> entries = getEntries(context);
        int surplus = entries.size() + 1 - MAX_ENTRIES;
        SharedPreferences.Editor editor = getPreferences(context).edit();
        for (JSONObject entry : entries) {
            if (surplus <= 0) break;
            if ("pending".equals(entry.optString("state"))) continue;
            editor.remove(entry.optString("requestId"));
            surplus--;
        }
        editor.apply();
    }

    private static List<JSONObject> getEntries(Context context) {
        List<JSONObject> entries = new ArrayList<>();
        for (String requestId : getPreferences(context).getAll().keySet()) {
            JSONObject entry = get(context, requestId);
            if (entry != null) entries.add(entry);
        }
        Collections.sort(entries, (a, b) -> Long.compare(a.optLong("tappedAt"), b.optLong("tappedAt")));
        return entries;
    }

    private static SharedPreferences getPreferences(Context context) {
        return context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE);
    }
}
