/*
 * Apache 2.0 License
 *
 * Sends the answer of a notification button to a server without opening the app.
 */
package de.appplant.cordova.plugin.localnotification.http;

import org.json.JSONException;
import org.json.JSONObject;

import java.io.IOException;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.MalformedURLException;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.Iterator;
import java.util.List;

/** One attempt to send a stored request. Uses no Android class besides org.json, so it runs in a unit test. */
final class HttpActionSender {

    enum Outcome { SENT, RETRY, FAILED }

    private static final int TIMEOUT_MS = 15000;
    private static final List<String> METHODS = Arrays.asList("POST", "PUT", "PATCH");
    private static final String[] FORWARDED_KEYS = {"requestId", "notification", "action", "tappedAt", "text", "body"};

    private HttpActionSender() {}

    /** Send the request and write attempts, status and error into the entry. */
    static Outcome send(JSONObject entry) throws JSONException {
        entry.put("attempts", entry.optInt("attempts") + 1);
        entry.remove("status");
        entry.remove("error");

        HttpURLConnection connection = null;
        try {
            byte[] body = buildBody(entry).toString().getBytes(StandardCharsets.UTF_8);
            String method = entry.getString("method");
            if (!METHODS.contains(method)) throw new IllegalArgumentException("Invalid method " + method);
            connection = (HttpURLConnection) new URL(entry.getString("url")).openConnection();
            connection.setRequestMethod(method);
            connection.setConnectTimeout(TIMEOUT_MS);
            connection.setReadTimeout(TIMEOUT_MS);
            connection.setUseCaches(false);
            // A redirect to a login page would answer with 200 although nothing was stored
            connection.setInstanceFollowRedirects(false);
            connection.setDoOutput(true);
            connection.setFixedLengthStreamingMode(body.length);
            connection.setRequestProperty("Content-Type", "application/json; charset=utf-8");
            JSONObject headers = entry.optJSONObject("headers");
            if (headers != null) {
                for (Iterator<String> names = headers.keys(); names.hasNext(); ) {
                    String name = names.next();
                    try {
                        // trim: a token often ends with a line break, for example from a Base64 encoder
                        connection.setRequestProperty(name, headers.getString(name).trim());
                    } catch (IllegalArgumentException e) {
                        // Without its text: that contains the value, which may be a token
                        throw new IllegalArgumentException("Invalid header " + name);
                    }
                }
            }
            connection.setRequestProperty("Idempotency-Key", entry.getString("requestId"));
            try (OutputStream out = connection.getOutputStream()) {
                out.write(body);
            }
            int status = connection.getResponseCode();
            entry.put("status", status);
            return outcomeOf(status);
        } catch (MalformedURLException | RuntimeException e) {
            // Not a URL, method or header that works, no attempt ever will. schedule() checks them in
            // JavaScript, but nobody has checked a request that came as a push.
            entry.put("error", e.toString());
            return Outcome.FAILED;
        } catch (IOException e) {
            entry.put("error", e.toString());
            return Outcome.RETRY;
        } finally {
            if (connection != null) connection.disconnect();
        }
    }

    static Outcome outcomeOf(int status) {
        if (status >= 200 && status < 300) return Outcome.SENT;
        // -1: not an HTTP answer
        return status < 200 || status == 408 || status == 429 || status >= 500 ? Outcome.RETRY : Outcome.FAILED;
    }

    static JSONObject buildBody(JSONObject entry) throws JSONException {
        JSONObject body = new JSONObject();
        for (String key : FORWARDED_KEYS) body.putOpt(key, entry.opt(key));
        return body.put("attempt", entry.getInt("attempts")).put("platform", "Android");
    }
}
