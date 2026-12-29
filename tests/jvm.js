// Shared by the tests that run Java classes of this plugin on the JVM: with the org.json of the Android SDK and small
// doubles for the rest of Android.
const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const sdk = process.env.ANDROID_HOME || path.join(os.homedir(), 'Library/Android/sdk');
const json = fs.existsSync(path.join(sdk, 'sources')) && fs.readdirSync(path.join(sdk, 'sources')).sort().reverse()
    .map(name => path.join(sdk, 'sources', name, 'org/json')).find(directory => fs.existsSync(directory));

/** Why these tests cannot run here, or false. */
exports.missing = spawnSync('javac', ['-version']).status !== 0 ? 'A JDK is required' :
    !json ? 'Sources of an Android platform are required (sdkmanager "sources;android-36")' : false;

const annotation = (pkg, name, body = '', target = '') => [`${pkg.replaceAll('.', '/')}/${name}.java`, `package ${pkg}; ${target} public @interface ${name} {${body}}`];
const TYPE_USE = '@java.lang.annotation.Target(java.lang.annotation.ElementType.TYPE_USE)';
const common = [
    annotation('android.compat.annotation', 'UnsupportedAppUsage', 'long trackingBug() default 0; int maxTargetSdk() default 0;'),
    annotation('android.annotation', 'SystemApi', 'enum Client {MODULE_LIBRARIES} Client client() default Client.MODULE_LIBRARIES;'),
    annotation('libcore.util', 'NonNull', '', TYPE_USE), annotation('libcore.util', 'Nullable', '', TYPE_USE), annotation('androidx.annotation', 'NonNull'),
    ['android/util/Log.java', `package android.util; public class Log {public static final StringBuilder all=new StringBuilder();
static int add(Object... parts){for(Object part:parts)all.append(part);all.append('\\n');return 0;} public static int d(String t,String s){return add(s);}
public static int e(String t,String s){return add(s);} public static int e(String t,String s,Throwable e){return add(s,e);}}`]
];

/**
 * Compile the doubles and the classes of the plugin, run the class main and return what it prints.
 * @param {Array} doubles [path, source] of each double and of the main class
 * @param {string[]} files classes of the plugin, relative to the root of the repository
 */
exports.run = function (doubles, files, main) {
    const root = fs.mkdtempSync(path.join(os.tmpdir(), 'local-notifications-jvm-'));
    try {
        const sources = [...common, ...doubles].map(([name, text]) => {
            const target = path.join(root, name);
            fs.mkdirSync(path.dirname(target), { recursive: true }); fs.writeFileSync(target, text); return target;
        });
        for (const name of ['JSON', 'JSONArray', 'JSONException', 'JSONObject', 'JSONStringer', 'JSONTokener']) sources.push(path.join(json, `${name}.java`));
        for (const name of files) sources.push(path.resolve(__dirname, '..', name));
        const compiled = spawnSync('javac', ['-nowarn', '-d', root, ...sources], { encoding: 'utf8', timeout: 60000 });
        assert.equal(compiled.status, 0, compiled.stderr);
        const result = spawnSync('java', ['-cp', root, main], { encoding: 'utf8', timeout: 60000 });
        assert.equal(result.status, 0, result.stderr);
        return result.stdout;
    } finally { fs.rmSync(root, { recursive: true, force: true }); }
};
