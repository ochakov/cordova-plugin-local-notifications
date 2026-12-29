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
import java.net.UnknownHostException;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.Iterator;
import java.util.List;
import java.util.regex.Pattern;

/** One attempt to send a stored request. Uses no Android class besides org.json, so it runs in a unit test. */
final class HttpActionSender {

    enum Outcome { SENT, RETRY, FAILED }

    private static final int TIMEOUT_MS = 15000;
    private static final List<String> METHODS = Arrays.asList("POST", "PUT", "PATCH");
    /** The same rule as in local-notification.js. Not with \w and \d: on Android they include other alphabets. */
    private static final Pattern VALID_URL = Pattern.compile(
        "https?://([a-z0-9_.-]+|\\[[0-9a-f:.]+\\])(:[0-9]+)?([/?]([a-z0-9_.~:/?@!$&'()*+,;=-]|%[0-9a-f]{2})*)?", Pattern.CASE_INSENSITIVE);
    private static final String[] FORWARDED_KEYS = {"requestId", "notification", "action", "tappedAt", "text", "body"};

    private HttpActionSender() {}

    /**
     * Send the request and write attempts, status and error into the entry. The error ends up in the log and in
     * JavaScript, so it must not contain the url or a header: both can contain a token.
     */
    static Outcome send(JSONObject entry) throws JSONException {
        entry.put("attempts", entry.optInt("attempts") + 1);
        entry.remove("status");
        entry.remove("error");

        // schedule() checks this in JavaScript, but nobody has checked a request that came as a push
        if (!VALID_URL.matcher(entry.optString("url")).matches()) return fail(entry, "invalid url");
        if (!METHODS.contains(entry.optString("method"))) return fail(entry, "invalid method");

        HttpURLConnection connection = null;
        try {
            byte[] body = buildBody(entry).toString().getBytes(StandardCharsets.UTF_8);
            connection = (HttpURLConnection) new URL(entry.getString("url")).openConnection();
            connection.setRequestMethod(entry.getString("method"));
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
                        return fail(entry, "invalid header " + name);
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
        } catch (MalformedURLException e) {
            return fail(entry, "invalid url");
        } catch (UnknownHostException e) {
            // For a host that cannot exist, like "a..b", Android writes the whole url into the text
            entry.put("error", e.getClass().getName());
            return Outcome.RETRY;
        } catch (IOException e) {
            entry.put("error", e.toString());
            return Outcome.RETRY;
        } catch (RuntimeException e) {
            return fail(entry, e.getClass().getName());
        } finally {
            if (connection != null) connection.disconnect();
        }
    }

    /** No attempt will ever work. */
    private static Outcome fail(JSONObject entry, String error) throws JSONException {
        entry.put("error", error);
        return Outcome.FAILED;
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
