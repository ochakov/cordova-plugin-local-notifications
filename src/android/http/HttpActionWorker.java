/*
 * Apache 2.0 License
 *
 * Sends the answer of a notification button to a server without opening the app.
 */
package de.appplant.cordova.plugin.localnotification.http;

import android.content.Context;
import android.util.Log;

import androidx.annotation.NonNull;
import androidx.work.Worker;
import androidx.work.WorkerParameters;

import org.json.JSONException;
import org.json.JSONObject;

import de.appplant.cordova.plugin.localnotification.LocalNotification;

/** Runs on a WorkManager thread, also in a process that Android started only for this. */
public class HttpActionWorker extends Worker {

    private static final String TAG = "HttpActionWorker";

    public HttpActionWorker(@NonNull Context context, @NonNull WorkerParameters parameters) {
        super(context, parameters);
    }

    @NonNull
    @Override
    public Result doWork() {
        JSONObject entry = HttpAction.get(getApplicationContext(), getInputData().getString(HttpAction.KEY_REQUEST_ID));
        if (entry == null || !"pending".equals(entry.optString("state"))) return Result.success();

        try {
            if (entry.getLong("expiresAt") <= System.currentTimeMillis()) {
                finish(entry.put("error", "expired"), "failed");
                return Result.failure();
            }

            HttpActionSender.Outcome outcome = HttpActionSender.send(entry);
            Log.d(TAG, "Request " + entry.optString("requestId") + ", attempt " + entry.optInt("attempts") +
                ": " + outcome + ", " + entry.opt("status") + ", " + entry.opt("error"));

            if (outcome == HttpActionSender.Outcome.RETRY) {
                HttpAction.store(getApplicationContext(), entry);
                return Result.retry();
            }
            boolean sent = outcome == HttpActionSender.Outcome.SENT;
            finish(entry, sent ? "sent" : "failed");
            return sent ? Result.success() : Result.failure();
        } catch (JSONException e) {
            Log.e(TAG, "Could not send request " + entry.optString("requestId"), e);
            return Result.failure();
        }
    }

    /** Final state: keep the result, forget everything that may be secret, tell a living web view. */
    private void finish(JSONObject entry, String state) throws JSONException {
        JSONObject result = HttpAction.toResult(entry)
            .put("state", state)
            .put("finishedAt", System.currentTimeMillis());
        HttpAction.store(getApplicationContext(), result);
        if (LocalNotification.isAppRunning()) LocalNotification.fireEvent("http", null, result);
    }
}
