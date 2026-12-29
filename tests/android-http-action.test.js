const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { test } = require('node:test');

// Runs HttpAction, HttpActionSender and HttpActionWorker on the JVM: with the org.json of the Android SDK,
// a real HTTP server, and small doubles for the rest of Android and for WorkManager.
const sdk = process.env.ANDROID_HOME || path.join(os.homedir(), 'Library/Android/sdk');
const json = fs.existsSync(path.join(sdk, 'sources')) && fs.readdirSync(path.join(sdk, 'sources')).sort().reverse()
    .map(name => path.join(sdk, 'sources', name, 'org/json')).find(directory => fs.existsSync(directory));
const missing = spawnSync('javac', ['-version']).status !== 0 ? 'A JDK is required' :
    !json ? 'Sources of an Android platform are required (sdkmanager "sources;android-36")' : false;

const annotation = (pkg, name, body = '', target = '') => [`${pkg.replaceAll('.', '/')}/${name}.java`, `package ${pkg}; ${target} public @interface ${name} {${body}}`];
const TYPE_USE = '@java.lang.annotation.Target(java.lang.annotation.ElementType.TYPE_USE)';
const work = (name, body) => [`androidx/work/${name}.java`, `package androidx.work; import java.util.*; import java.util.concurrent.TimeUnit; ${body}`];
const plugin = (name, body) => [`de/appplant/cordova/plugin/localnotification/${name}.java`, `package de.appplant.cordova.plugin.localnotification;
import org.json.*; import java.util.*; ${body}`];

const sources = Object.fromEntries([
    annotation('android.compat.annotation', 'UnsupportedAppUsage', 'long trackingBug() default 0; int maxTargetSdk() default 0;'),
    annotation('android.annotation', 'SystemApi', 'enum Client {MODULE_LIBRARIES} Client client() default Client.MODULE_LIBRARIES;'),
    annotation('libcore.util', 'NonNull', '', TYPE_USE), annotation('libcore.util', 'Nullable', '', TYPE_USE), annotation('androidx.annotation', 'NonNull'),
    ['android/os/Build.java', `package android.os; public class Build {
public static class VERSION {public static int SDK_INT=36;} public static class VERSION_CODES {public static final int S=31;}}`],
    ['android/util/Log.java', `package android.util; public class Log {public static final StringBuilder all=new StringBuilder();
public static int d(String t,String s){all.append(s).append('\\n');return 0;} public static int e(String t,String s,Throwable e){all.append(s).append(e).append('\\n');return 0;}}`],
    ['android/content/Context.java', `package android.content; import java.util.*; public class Context {
public static final int MODE_PRIVATE=0; public final Map<String,Prefs> files=new HashMap<>(); public Context getApplicationContext(){return this;}
public SharedPreferences getSharedPreferences(String name,int mode){return files.computeIfAbsent(name,n->new Prefs());}
public static class Prefs implements SharedPreferences,SharedPreferences.Editor {public final Map<String,String> data=new LinkedHashMap<>();
public String getString(String k,String d){return data.getOrDefault(k,d);} public Map<String,?> getAll(){return new HashMap<>(data);}
public Editor edit(){return this;} public Editor putString(String k,String v){data.put(k,v);return this;}
public Editor remove(String k){data.remove(k);return this;} public void apply(){} public boolean commit(){return true;}}}`],
    ['android/content/SharedPreferences.java', `package android.content; import java.util.*; public interface SharedPreferences {
String getString(String k,String d); Map<String,?> getAll(); Editor edit();
interface Editor {Editor putString(String k,String v);Editor remove(String k);void apply();boolean commit();}}`],
    work('BackoffPolicy', 'public enum BackoffPolicy {LINEAR,EXPONENTIAL}'),
    work('NetworkType', 'public enum NetworkType {CONNECTED}'),
    work('ExistingWorkPolicy', 'public enum ExistingWorkPolicy {KEEP,REPLACE}'),
    work('OutOfQuotaPolicy', 'public enum OutOfQuotaPolicy {RUN_AS_NON_EXPEDITED_WORK_REQUEST}'),
    work('Constraints', `public class Constraints {public NetworkType network;
public static class Builder {final Constraints c=new Constraints();public Builder setRequiredNetworkType(NetworkType n){c.network=n;return this;}public Constraints build(){return c;}}}`),
    work('Data', `public class Data {final Map<String,String> values=new HashMap<>();public String getString(String k){return values.get(k);}
public static class Builder {final Data d=new Data();public Builder putString(String k,String v){d.values.put(k,v);return this;}public Data build(){return d;}}}`),
    work('OneTimeWorkRequest', `public class OneTimeWorkRequest {public Class<?> worker;public Data input;public Constraints constraints;public boolean expedited;public long backoff;
public static class Builder {final OneTimeWorkRequest r=new OneTimeWorkRequest();public Builder(Class<?> w){r.worker=w;}
public Builder setInputData(Data d){r.input=d;return this;} public Builder setConstraints(Constraints c){r.constraints=c;return this;}
public Builder setBackoffCriteria(BackoffPolicy p,long d,TimeUnit u){r.backoff=u.toMillis(d);return this;}
public Builder setExpedited(OutOfQuotaPolicy p){r.expedited=true;return this;} public OneTimeWorkRequest build(){return r;}}}`),
    work('WorkManager', `public class WorkManager {public static final Map<String,OneTimeWorkRequest> queue=new LinkedHashMap<>();
public static WorkManager getInstance(android.content.Context c){return new WorkManager();}
public void enqueueUniqueWork(String name,ExistingWorkPolicy p,OneTimeWorkRequest r){if(p!=ExistingWorkPolicy.KEEP)throw new IllegalStateException();queue.putIfAbsent(name,r);}}`),
    work('WorkerParameters', 'public class WorkerParameters {public final Data input;public WorkerParameters(Data d){input=d;}}'),
    work('ListenableWorker', 'public class ListenableWorker {public enum Result {SUCCESS,RETRY,FAILURE;public static Result success(){return SUCCESS;}public static Result retry(){return RETRY;}public static Result failure(){return FAILURE;}}}'),
    work('Worker', `public abstract class Worker extends ListenableWorker {final android.content.Context c;final WorkerParameters p;
public Worker(android.content.Context c,WorkerParameters p){this.c=c;this.p=p;} public abstract Result doWork();
public android.content.Context getApplicationContext(){return c;} public Data getInputData(){return p.input;}}`),
    plugin('LocalNotificationRequest', 'public class LocalNotificationRequest {}'),
    plugin('Options', 'public class Options {final JSONObject http;public Options(JSONObject h){http=h;}public JSONObject getHttp(){return http;}public Integer getId(){return 101;}}'),
    plugin('LocalNotification', `public class LocalNotification {public static boolean running;public static final List<JSONObject> events=new ArrayList<>();
public static boolean isAppRunning(){return running;} public static void fireEvent(String e,LocalNotificationRequest n,JSONObject d){if(!e.equals("http"))throw new IllegalStateException(e);events.add(d);}}`),
    ['HttpActionTest.java', `
import android.content.Context; import android.os.Build; import android.util.Log; import androidx.work.*;
import com.sun.net.httpserver.*; import org.json.*; import java.net.*; import java.nio.charset.StandardCharsets; import java.util.*;
import de.appplant.cordova.plugin.localnotification.*; import de.appplant.cordova.plugin.localnotification.http.*;

public class HttpActionTest {
    static class Received { String method, path; Headers headers; JSONObject body; }
    static final List<Received> received = new ArrayList<>();
    static final Deque<Integer> statuses = new ArrayDeque<>();
    static Context context;
    static String url;

    static void check(boolean ok, String message) { if (!ok) throw new AssertionError(message); }
    static void equal(Object actual, Object expected, String message) {
        check(String.valueOf(expected).equals(String.valueOf(actual)), message + ": expected " + expected + ", got " + actual);
    }
    static JSONObject http() throws JSONException {
        return new JSONObject().put("url", url).put("method", "POST")
            .put("headers", new JSONObject().put("Authorization", "Bearer secret")).put("body", new JSONObject().put("visit", 7));
    }
    static void reset(Integer... answers) {
        context = new Context(); received.clear(); statuses.clear(); statuses.addAll(Arrays.asList(answers));
        WorkManager.queue.clear(); LocalNotification.events.clear(); LocalNotification.running = false; Build.VERSION.SDK_INT = 36;
    }
    static void tap(JSONObject http, String action, String text) { HttpAction.send(context, new Options(http), action, text); }
    /** What WorkManager does with the only work in its queue. */
    static ListenableWorker.Result work() {
        check(WorkManager.queue.size() == 1, "works: " + WorkManager.queue.size());
        return new HttpActionWorker(context, new WorkerParameters(WorkManager.queue.values().iterator().next().input)).doWork();
    }
    static JSONObject result() throws JSONException {
        JSONArray results = HttpAction.getResults(context);
        equal(results.length(), 1, "results");
        return results.getJSONObject(0);
    }
    static String stored() { return context.files.get("LocalNotificationHttp").data.toString(); }

    static void sendsTheAnswerAndForgetsTheToken() throws Exception {
        reset(200);
        LocalNotification.running = true;
        tap(http(), "ACT_TEXT", "On my way");
        equal(context.files.keySet(), "[LocalNotificationHttp]", "own preferences file");
        equal(result().getString("state"), "pending", "state before");
        OneTimeWorkRequest request = WorkManager.queue.values().iterator().next();
        check(request.expedited && request.constraints.network == NetworkType.CONNECTED && request.backoff == 10000, "work request");
        equal(work(), "SUCCESS", "work");
        Received sent = received.get(0);
        equal(received.size() + sent.method + sent.path, "1POST/answer", "request");
        equal(sent.headers.getFirst("Authorization"), "Bearer secret", "header");
        check(sent.headers.getFirst("Content-Type").startsWith("application/json"), "content type");
        equal(sent.headers.getFirst("Idempotency-Key"), sent.body.getString("requestId"), "idempotency key");
        equal(sent.body.getString("action") + sent.body.getInt("notification") + sent.body.getString("text") + sent.body.getJSONObject("body").getInt("visit")
            + sent.body.getInt("attempt") + sent.body.getString("platform"), "ACT_TEXT101On my way71Android", "body");
        JSONObject result = result();
        equal(result.getString("state") + result.getInt("status") + result.getInt("attempts"), "sent2001", "result");
        check(result.getLong("finishedAt") >= result.getLong("tappedAt"), "finishedAt");
        equal(LocalNotification.events.size(), 1, "events");
        for (String text : new String[] {stored(), HttpAction.getResults(context).toString(), LocalNotification.events.toString(), Log.all.toString()})
            check(!text.matches("(?s).*(secret|127\\\\.0\\\\.0\\\\.1|visit|On my way).*"), "private data left: " + text);
    }

    static void retriesTemporaryErrorsWithTheSameId() throws Exception {
        reset(503, 408, 429, 200);
        tap(http(), "ACT_OK", null);
        for (int i = 0; i < 3; i++) equal(work(), "RETRY", "work " + i);
        equal(result().getString("state"), "pending", "state");
        check(stored().contains("secret"), "token needed for the next attempt");
        equal(work(), "SUCCESS", "last work");
        Set<String> ids = new HashSet<>();
        for (int i = 0; i < 4; i++) { ids.add(received.get(i).headers.getFirst("Idempotency-Key")); equal(received.get(i).body.getInt("attempt"), i + 1, "attempt"); }
        equal(ids.size(), 1, "ids");
        equal(LocalNotification.events.size(), 0, "no event without a web view");
        equal(work(), "SUCCESS", "a second run of finished work");
        equal(received.size(), 4, "requests");
    }

    static void retriesWithoutServer() throws Exception {
        reset();
        ServerSocket socket = new ServerSocket(0); int closed = socket.getLocalPort(); socket.close();
        tap(http().put("url", "http://127.0.0.1:" + closed + "/"), "ACT_OK", null);
        equal(work(), "RETRY", "work");
        check(result().getString("error").contains("ConnectException"), "error");
    }

    static void givesUpOnPermanentErrors() throws Exception {
        for (int status : new int[] {302, 400, 401, 404}) {
            reset(status);
            tap(http(), "ACT_OK", null);
            equal(work(), "FAILURE", "work " + status);
            equal(received.size(), 1, "redirect followed");
            equal(result().getString("state") + result().getInt("status"), "failed" + status, "result");
            check(!stored().contains("secret"), "token left");
        }
        reset();
        tap(http().put("url", "https://exa mple"), "ACT_OK", null);
        check(work() != ListenableWorker.Result.SUCCESS, "invalid url");
        reset();
        tap(http().put("expiresAt", 1000), "ACT_OK", null);
        equal(work(), "FAILURE", "expired");
        equal(received.size() + result().getString("state") + result().getString("error"), "0failedexpired", "expired result");
    }

    static void onlyChosenButtonsSend() throws Exception {
        reset(200);
        tap(null, "ACT_OK", null);
        tap(http().put("actions", new JSONArray().put("ACT_PANIC")), "ACT_OK", null);
        equal(WorkManager.queue.size() + "/" + HttpAction.getResults(context).length(), "0/0", "sent although not chosen");
        tap(http().put("actions", new JSONArray().put("ACT_PANIC")), "ACT_PANIC", null);
        equal(work(), "SUCCESS", "chosen");
        Build.VERSION.SDK_INT = 30; WorkManager.queue.clear();
        tap(http(), "ACT_OK", null);
        check(!WorkManager.queue.values().iterator().next().expedited, "expedited below Android 12 needs a foreground service");
    }

    static void storage() throws Exception {
        reset(200);
        tap(http(), "ACT_OK", null);
        WorkManager.queue.clear();
        HttpAction.enqueuePending(context);
        equal(work(), "SUCCESS", "request without its work");
        tap(http(), "PENDING", null);
        HttpAction.clearResults(context);
        equal(result().getString("action"), "PENDING", "pending requests survive clearResults");
        for (int i = 0; i < 120; i++) { WorkManager.queue.clear(); statuses.add(200); tap(http(), "N" + i, null); work(); }
        JSONArray results = HttpAction.getResults(context);
        equal(results.length(), 100, "limit");
        equal(results.getJSONObject(0).getString("action") + results.getJSONObject(99).getString("action"), "PENDINGN119", "oldest finished ones go first");
    }

    public static void main(String[] args) throws Exception {
        HttpServer server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
        server.createContext("/", exchange -> {
            try {
                Received request = new Received();
                request.method = exchange.getRequestMethod(); request.path = exchange.getRequestURI().getPath(); request.headers = exchange.getRequestHeaders();
                request.body = new JSONObject(new String(exchange.getRequestBody().readAllBytes(), StandardCharsets.UTF_8));
                received.add(request);
                int status = statuses.isEmpty() ? 200 : statuses.poll();
                if (status == 302) exchange.getResponseHeaders().add("Location", "/login");
                exchange.sendResponseHeaders(status, -1);
            } catch (JSONException e) { throw new IllegalStateException(e); } finally { exchange.close(); }
        });
        server.start();
        url = "http://127.0.0.1:" + server.getAddress().getPort() + "/answer";
        try {
            sendsTheAnswerAndForgetsTheToken(); retriesTemporaryErrorsWithTheSameId(); retriesWithoutServer();
            givesUpOnPermanentErrors(); onlyChosenButtonsSend(); storage();
            System.out.println("HTTP_ACTION_ALL_PASS");
            System.exit(0);
        } catch (Throwable e) { e.printStackTrace(); System.exit(1); }
    }
}`]
]);

test('Android http action: storage, sending, retries and what is left behind', { skip: missing }, () => {
    const root = fs.mkdtempSync(path.join(os.tmpdir(), 'notification-http-'));
    try {
        const files = Object.entries(sources).map(([name, text]) => {
            const target = path.join(root, name);
            fs.mkdirSync(path.dirname(target), { recursive: true }); fs.writeFileSync(target, text); return target;
        });
        for (const name of ['JSON', 'JSONArray', 'JSONException', 'JSONObject', 'JSONStringer', 'JSONTokener']) files.push(path.join(json, `${name}.java`));
        for (const name of ['HttpAction', 'HttpActionSender', 'HttpActionWorker']) files.push(path.resolve(__dirname, `../src/android/http/${name}.java`));
        const compiled = spawnSync('javac', ['-nowarn', '-d', root, ...files], { encoding: 'utf8', timeout: 60000 });
        assert.equal(compiled.status, 0, compiled.stderr);
        const result = spawnSync('java', ['-cp', root, 'HttpActionTest'], { encoding: 'utf8', timeout: 60000 });
        assert.equal(result.status, 0, result.stderr);
        assert.match(result.stdout, /HTTP_ACTION_ALL_PASS/);
    } finally { fs.rmSync(root, { recursive: true, force: true }); }
});
