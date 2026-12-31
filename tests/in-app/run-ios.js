/*
 * Runs the JavaScript and button tests inside the real app on a booted simulator.
 *   node tests/in-app/run-ios.js --udid <simulator> [--app <app of make-app.sh>] [--bundle com.patrol-it]
 *        [--host online.patrol-it.com] [--ready <css selector>] [--only test3ButtonAfterTheAppWasTerminated] [--out <directory>]
 * --app installs the app first.
 */
const { spawn, spawnSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { parseArgs } = require('node:util');
const { start } = require('./server');

const { values: args } = parseArgs({ options: {
    udid: { type: 'string' }, app: { type: 'string' }, bundle: { type: 'string', default: 'com.patrol-it' },
    host: { type: 'string', default: 'online.patrol-it.com' }, ready: { type: 'string', default: 'input[type=password]' },
    only: { type: 'string', multiple: true, default: [] }, out: { type: 'string', default: path.join(os.tmpdir(), 'ln-button-tests') }
} });

(async () => {
    const out = path.resolve(args.out);
    fs.mkdirSync(out, { recursive: true });
    const made = spawnSync('ruby', [path.join(__dirname, 'ios/make-project.rb'), out], { encoding: 'utf8', env: { ...process.env, LANG: 'en_US.UTF-8' } });
    if (made.status !== 0) throw new Error(made.stderr);

    if (args.app) {
        const installed = spawnSync('xcrun', ['simctl', 'install', args.udid, args.app], { encoding: 'utf8' });
        if (installed.status !== 0) throw new Error(installed.stderr);
    }
    // The JSON that Apple delivers to the phone. FCM sends strings and adds its message id, a server that talks to Apple
    // directly can also send an object ("direct"). "ordinary" is a push that has nothing to do with this plugin.
    // "actions" are the buttons that send a request, otherwise all. "popup" is the option of that name, "group" the action group.
    // "real" only prints what somebody has to send, for --only testRealPush.
    const push = ({ direct, ordinary, real, actions, popup, group = 'LN_TEST', text = 'Question of the server' }, visit) => {
        const question = { id: 990101, title: 'Are you OK?', text, actions: group, popup,
            http: { url: server.answerUrl, headers: { Authorization: 'Bearer one-time-token' }, body: { visit }, actions } };
        const payload = { aps: { alert: { title: question.title, body: question.text }, sound: 'default', category: question.actions } };
        Object.assign(payload, ordinary ? { hello: 'world' } : { local_notification: direct ? question : JSON.stringify(question) });
        if (real) return printRequests(payload, server.log.find(entry => entry.type === 'armed').data.tokens);
        if (!direct) payload['gcm.message_id'] = `test-${Date.now()}`;
        const sent = spawnSync('xcrun', ['simctl', 'push', args.udid, args.bundle, '-'], { input: JSON.stringify(payload), encoding: 'utf8' });
        if (sent.status !== 0) console.log(`error: simctl push: ${sent.stderr}`);
    };
    const printRequests = (payload, { fcm, apns, errors }) => {
        const headers = { 'apns-push-type': 'alert', 'apns-priority': '10', 'apns-expiration': `${Math.floor(Date.now() / 1000) + 600}`, 'apns-collapse-id': '990101' };
        const google = fcm ? `POST https://fcm.googleapis.com/v1/projects/<project>/messages:send\n${JSON.stringify({ message: { token: fcm, apns: { headers, payload } } }, null, 2)}`
            : `not possible, the app has no FCM token: ${errors.getToken}`;
        console.log(`Send one of these within 10 minutes.
Through Google: ${google}
To Apple: POST https://api.sandbox.push.apple.com/3/device/${apns}\n${JSON.stringify({ ...headers, 'apns-topic': args.bundle }, null, 2)}\n${JSON.stringify(payload, null, 2)}`);
    };
    const server = await start(8787, push);
    // xcodebuild hands TEST_RUNNER_<name> to the tests as <name>
    const env = { ...process.env, TEST_RUNNER_LN_SERVER: server.url, TEST_RUNNER_LN_ANSWER: server.answerUrl, TEST_RUNNER_LN_TOKEN: 'one-time-token',
        TEST_RUNNER_LN_BUNDLE_ID: args.bundle, TEST_RUNNER_LN_HOST: args.host, TEST_RUNNER_LN_READY: args.ready };
    const xcodebuild = spawn('xcodebuild', ['test', '-project', path.join(out, 'ButtonTapTests.xcodeproj'), '-scheme', 'ButtonTapTests',
        '-destination', `platform=iOS Simulator,id=${args.udid}`, '-derivedDataPath', path.join(out, 'dd'), '-parallel-testing-enabled', 'NO',
        ...args.only.map(name => `-only-testing:ButtonTapTests/ButtonTapTests/${name}`),
        ...(args.only.length ? [] : ['-skip-testing:ButtonTapTests/ButtonTapTests/testRealPush'])], { env });
    let rest = '';
    const all = fs.createWriteStream(path.join(out, 'xcodebuild.log'));
    const show = chunk => {
        all.write(chunk);
        const lines = (rest + chunk).split('\n');
        rest = lines.pop();
        for (const line of lines) if (/^LN_|error:|^Test Case .*(passed|failed)|\*\* TEST/.test(line)) console.log(line);
    };
    xcodebuild.stdout.on('data', show);
    xcodebuild.stderr.on('data', show);
    const code = await new Promise(resolve => xcodebuild.on('close', resolve));
    fs.writeFileSync(path.join(out, 'server-log.json'), JSON.stringify(server.history, null, 1));
    await server.stop();
    console.log(code === 0 ? 'PASS' : `FAIL, see ${out}/xcodebuild.log and server-log.json`);
    process.exit(code === 0 ? 0 : 1);
})().catch(error => { console.error(error); process.exit(1); });
