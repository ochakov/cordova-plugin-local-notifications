package de.appplant.cordova.plugin.localnotification.tests;

import android.app.Activity;
import android.content.SharedPreferences;

import org.apache.cordova.CallbackContext;
import org.apache.cordova.CordovaPlugin;
import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;

public class LocalNotificationTests extends CordovaPlugin {

    private String config;

    /** Read here (onload), because phonegap-nfc replaces the launch intent later. */
    @Override
    protected void pluginInitialize() {
        config = cordova.getActivity().getIntent().getStringExtra("LN_TESTS");
        if (config != null) getPreferences().edit().putString("LN_TESTS", config).apply();
    }

    private SharedPreferences getPreferences() {
        return cordova.getActivity().getSharedPreferences("LocalNotificationTests", Activity.MODE_PRIVATE);
    }

    @Override
    public boolean execute(String action, JSONArray args, CallbackContext callbackContext) throws JSONException {
        // LN_TESTS is missing if a notification started the app, the page then gets the last one with started: false
        if (action.equals("config")) {
            callbackContext.success(new JSONObject()
                .put("started", config != null)
                .put("config", getPreferences().getString("LN_TESTS", null)));
            return true;
        }
        if (action.equals("report")) {
            cordova.getThreadPool().execute(() -> report(args.optString(0), args.optString(1), callbackContext));
            return true;
        }
        return false;
    }

    private void report(String url, String json, CallbackContext callbackContext) {
        try {
            HttpURLConnection connection = (HttpURLConnection) new URL(url).openConnection();
            connection.setDoOutput(true);
            try (OutputStream out = connection.getOutputStream()) {
                out.write(json.getBytes(StandardCharsets.UTF_8));
            }
            connection.getResponseCode();
            connection.disconnect();
            callbackContext.success();
        } catch (Exception e) {
            callbackContext.error(e.toString());
        }
    }
}
