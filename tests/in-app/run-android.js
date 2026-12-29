/*
 * Runs the JavaScript and button tests inside the real app on an emulator or a phone.
 *   node tests/in-app/run-android.js --serial emulator-5554 [--app <apk of make-app.sh>] [--package com.patrol_it]
 *        [--host online.patrol-it.com] [--ready <css selector>] [--only killed --only offline] [--out <directory>]
 * The screen must be on and unlocked, without a PIN. --app installs the app first.
 */
const { execFileSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { parseArgs } = require('node:util');
const { start } = require('./server');

const { values: args } = parseArgs({ options: {
    serial: { type: 'string' }, app: { type: 'string' }, package: { type: 'string', default: 'com.patrol_it' },
    host: { type: 'string', default: 'online.patrol-it.com' }, ready: { type: 'string', default: 'input[type=password]' },
    only: { type: 'string', multiple: true, default: [] }, out: { type: 'string', default: path.join(os.tmpdir(), 'ln-button-tests-android') }
} });
const ADB = path.join(process.env.ANDROID_HOME || path.join(os.homedir(), 'Library/Android/sdk'), 'platform-tools/adb');
const TOKEN = 'one-time-token';
const PIN = '1111';
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
const adb = (...command) => execFileSync(ADB, [...(args.serial ? ['-s', args.serial] : []), ...command], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'], timeout: 60000 });
/** One string, because adb joins its arguments and the shell of the device splits them again. */
const shell = command => adb('shell', command);
const quote = text => `'${text.replaceAll("'", "'\\''")}'`;

function assert(condition, message) { if (!condition) throw new Error(message); }
function equal(actual, expected, message) { assert(actual === expected, `${message}: expected ${expected}, got ${actual}`); }

async function until(what, seconds, probe) {
    for (const end = Date.now() + seconds * 1000; ;) {
        const value = probe();
        if (value) return value;
        assert(Date.now() < end, `timeout after ${seconds} s: ${what}`);
        await sleep(500);
    }
}

let server;

/** @param more what the suite needs, see www/tests.js */
function launch(suite, more) {
    const config = { server: server.url, answer: server.answerUrl, token: TOKEN, host: args.host, ready: args.ready, suite, ...more };
    // NEW_TASK | CLEAR_TASK: a task that is still in Recents would come back with its old intent
    shell(`am start -f 0x10008000 -n ${args.package}/.MainActivity --es LN_TESTS ${quote(JSON.stringify(config))}`);
}

const pid = () => { try { return shell(`pidof ${args.package}`).trim(); } catch (e) { return ''; } };
// The second name is the one of Android 9 and older
const isInFront = () => /(topResumedActivity=|mResumedActivity: ).*/.exec(shell('dumpsys activity activities'))?.[0].includes(args.package) || false;
const isOffline = () => /Active default network: none/.test(shell('dumpsys connectivity'));
const isLocked = () => /mDreamingLockscreen=true|isKeyguardShowing=true/.test(shell('dumpsys window'));
const home = () => shell('input keyevent KEYCODE_HOME');

/** Start the app and let the page schedule a notification with buttons. */
async function arm(more) {
    shell(`am force-stop ${args.package}; am clear-exit-info --user current ${args.package} || true`);
    launch('arm', more);
    await server.until('armed', 90);
    home();
    await sleep(1500);
}

/** End the process as Android does when it needs memory. Notifications stay, unlike after a force stop. */
async function kill() {
    await until('process ended', 40, () => { shell(`am kill ${args.package}`); return !pid(); });
}

function nodes() {
    let xml = '';
    try { xml = adb('exec-out', 'uiautomator', 'dump', '/dev/tty'); } catch (e) { /* the screen was not idle */ }
    return [...xml.matchAll(/<node [^>]*>/g)].map(([node]) => {
        const get = name => new RegExp(` ${name}="([^"]*)"`).exec(node)?.[1] || '';
        const [x1, y1, x2, y2] = (get('bounds').match(/\d+/g) || []).map(Number);
        return { text: get('text'), description: get('content-desc'), id: get('resource-id'), x: (x1 + x2) / 2, y: (y1 + y2) / 2 };
    });
}

async function tapNode(what, match, seconds = 20) {
    const node = await until(what, seconds, () => nodes().find(match));
    shell(`input tap ${node.x} ${node.y}`);
    return node;
}

/** Type an answer into the test notification and send it. */
async function reply(text) {
    await tap('Reply');
    await sleep(1500);
    shell(`input text ${text.replaceAll(' ', '%s')}`);
    await tapNode('send button', node => /^send$/i.test(node.description) || /remote_input_send/.test(node.id));
    equal((await expectAnswer('ACT_TEXT')).text, text, 'text');
}

/** Set a PIN, lock the device and wake it up again, so that the lock screen shows. */
async function onLockScreen(test) {
    shell(`locksettings set-pin ${PIN}`);
    try {
        shell('input keyevent KEYCODE_SLEEP');
        await sleep(1500);
        shell('input keyevent KEYCODE_WAKEUP');
        await sleep(1500);
        assert(isLocked(), 'the device is not locked');
        await test();
    } finally {
        // Unlock first: Android 9 keeps asking for a PIN that was removed while it was locked
        if (isLocked()) shell(`input keyevent KEYCODE_WAKEUP; wm dismiss-keyguard; sleep 1; input text ${PIN}; input keyevent KEYCODE_ENTER; sleep 1`);
        shell(`locksettings clear --old ${PIN}`);
    }
}

/** Tap a button of the test notification in the notification shade, or on the lock screen. Resolves with the time of the tap. */
async function tap(button, isLocked = false) {
    if (!isLocked) shell('cmd statusbar expand-notifications');
    await sleep(1000);
    return until(`button ${button}`, 60, () => {
        const all = nodes();
        const found = all.find(node => node.text.toLowerCase() === button.toLowerCase());
        if (found) {
            const time = Date.now();
            shell(`input tap ${found.x} ${found.y}`);
            return time;
        }
        const title = all.find(node => node.text === 'Are you OK?');
        const expand = title && all.filter(node => /^expand/i.test(node.description) || /expand_button/.test(node.id))
            .sort((a, b) => Math.abs(a.y - title.y) - Math.abs(b.y - title.y))[0];
        // On the lock screen a tap means "open", so pull the notification down there
        if (expand) shell(isLocked ? `input swipe ${title.x} ${title.y} ${title.x} ${title.y + 600} 400` : `input tap ${expand.x} ${expand.y}`);
        return false;
    });
}

const answers = () => server.log.filter(entry => entry.type === 'answer');

/** Whoever connects the phone to a computer can read the log of all apps. */
function expectNoTokenInLog(since) {
    const lines = adb('logcat', '-t', `${since}.000`, '-e', TOKEN).split('\n').filter(line => line.includes(TOKEN));
    assert(!lines.length, `the token is in the log: ${lines[0]}`);
}

async function expectAnswer(action, seconds = 30) {
    const { data, headers } = await server.until('answer', seconds);
    equal(data.action, action, 'action');
    equal(data.platform, 'Android', 'platform');
    equal(headers.authorization, `Bearer ${TOKEN}`, 'Authorization');
    equal(headers['idempotency-key'], data.requestId, 'Idempotency-Key');
    return data;
}

/** How often Android itself ended the app during this test, for lack of memory: signal 9 or "low memory" (Android 11 or newer). */
const endedByAndroid = () => (shell(`dumpsys activity exit-info ${args.package}`).match(new RegExp(`process=${args.package} reason=[23] `, 'g')) || []).length;

/** What Android did meanwhile, as a hint next to a failure. */
function hints(since) {
    const lines = adb('logcat', '-t', `${since}.000`, '-e', 'No space left on device|Failed to free [0-9]+ on storage');
    const found = [];
    if (endedByAndroid()) found.push('Android ended the app during this test, for lack of memory');
    if (/No space left|Failed to free/.test(lines)) found.push('the storage of the phone was full');
    return found.length ? ` (${found.join('; ')})` : '';
}

/** The next start of the app knows what happened while it was not running, and does not send again. */
async function verify(answer, state) {
    launch('verify');
    const { data } = await server.until('verify', 90);
    equal(data.results.map(result => result.state).join(), state, 'getHttpResults');
    equal(data.results[0].requestId, answer.requestId, 'requestId');
    // If the app is ended while it sends, the same request comes again, but the phone counts one attempt
    const requests = answers();
    const twice = requests.length - data.results[0].attempts;
    assert(requests.every(entry => entry.data.requestId === answer.requestId), 'the server got different request ids');
    assert(twice >= 0 && twice <= endedByAndroid(), `the server got ${requests.length} requests, the phone counts ${data.results[0].attempts}`);
    if (twice) console.log(`     Android ended the app while it was sending, so the server got the request again (${twice} x)`);
    return data;
}

const call = path => fetch(`${server.url}/${path[0]}`, { method: 'POST', body: JSON.stringify(path[1] || {}) });

/**
 * Hand a message to the app as Google Play services does: a broadcast to the receiver of the FCM SDK with one extra per
 * data key. Only Play services may send it, so make-app.sh takes the permission off that receiver.
 */
function push(data) {
    const extras = Object.entries({ 'google.message_id': `test-${Date.now()}`, from: '1', ...data })
        .map(([key, value]) => `--es ${key} ${quote(typeof value === 'string' ? value : JSON.stringify(value))}`).join(' ');
    shell(`am broadcast -a com.google.android.c2dm.intent.RECEIVE -p ${args.package} ${extras}`);
}

/** Start the app and let the page register the buttons, then close the app. */
async function armPush(close = kill, suite = 'push') {
    shell(`am force-stop ${args.package}; am clear-exit-info --user current ${args.package} || true`);
    launch(suite);
    const { data } = await server.until('armed', 90);
    assert(data.canReceivePush, 'the plugin in the folder push is not installed');
    if (close) { home(); await sleep(1500); await close(); }
    return data;
}

/** The question of the server. Its answer belongs to the test that armed the app last. */
const question = () => ({
    id: 990101, title: 'Are you OK?', text: 'Question of the server', actions: 'LN_TEST',
    androidChannelId: 'ln_test', androidChannelName: 'Tests', androidChannelImportance: 4,
    http: {
        url: server.answerUrl, headers: { Authorization: `Bearer ${TOKEN}` },
        body: { visit: server.log.find(entry => entry.type === 'armed').data.visit, from: 'server' }
    }
});

const isShown = () => new RegExp(`NotificationRecord\\(.*\\|${args.package}\\|990101\\|`).test(shell('dumpsys notification'));

/** The user closes the app in the app switcher. */
async function swipeAway() {
    const task = shell('am stack list').split(/Task id=|Stack id=/).find(part => part.includes(`: ${args.package}/`));
    shell(`am stack remove ${parseInt(task)}`);
    await until('process ended', 20, () => !pid());
}

const tests = {
    async api() {
        shell(`am force-stop ${args.package}`);
        launch('api');
        const { data } = await server.until('api', 120);
        console.log(`LN_API ${JSON.stringify(data)}`);
        const failed = data.results.filter(result => !result.ok);
        assert(data.results.length && !failed.length, failed.map(result => `${result.name}: ${result.error}`).join('; '));
    },
    async background() {
        await arm({ update: { text: 'Changed by update()' } });
        await tap('I am OK');
        await expectAnswer('ACT_OK');
        assert(!isInFront(), 'the app was opened');
        const event = await server.until('event', 10, entry => entry.data.event === 'ACT_OK');
        return `JavaScript event with the page ${event.data.visible}`;
    },
    async killed() {
        await arm();
        await kill();
        const tapped = await tap('I am OK');
        const answer = await expectAnswer('ACT_OK');
        const ms = answers()[0].at - tapped;
        assert(!isInFront(), 'the app was opened');
        await verify(answer, 'sent');
        return `answer ${ms} ms after the tap`;
    },
    /** As in real life: Android ended the process before the notification is due. Without exact alarms it comes late. */
    async scheduled() {
        const allowExactAlarms = mode => {
            try { shell(`cmd appops set ${args.package} SCHEDULE_EXACT_ALARM ${mode}`); } catch (e) { /* Android 11 and older */ }
        };
        allowExactAlarms('allow');
        try {
            await arm({ options: { trigger: { in: 20, unit: 'second' } } });
            await kill();
            const due = server.log.find(entry => entry.type === 'armed').at + 20000;
            await until('notification', 60, isShown);
            const late = Date.now() - due;
            assert(late < 5000, `the notification came ${late} ms late`);
            await tap('I am OK');
            await expectAnswer('ACT_OK');
            assert(!isInFront(), 'the app was opened');
            return `notification ${late} ms after its time`;
        } finally {
            allowExactAlarms('default');
        }
    },
    async opens() {
        await arm();
        await kill();
        await call(['script', { delay: 10000 }]);
        const tapped = await tap('No, panic!');
        await until('app in front, although the server is slow', 8, isInFront);
        const ms = Date.now() - tapped;
        await expectAnswer('ACT_PANIC');
        for (const event of ['ACT_PANIC', 'http']) await server.until('event', 60, entry => entry.data.event === event);
        return `in front after ${ms} ms`;
    },
    async text() {
        await arm();
        await kill();
        await reply('On my way');
        await until('notification gone', 10, () => !isShown());
    },
    /** The app has given the group other buttons since the notification was shown, for example after an update. */
    async textOfOldButton() {
        await arm({ regroup: [{ id: 'ACT_NEW', title: 'New' }] });
        await kill();
        await reply('On my way');
        await until('notification gone', 10, () => !isShown());
    },
    /** The app or the server reacts to the answer with the same id. The old notification goes half a second later, the new one stays. */
    async textThenNew() {
        await arm({ react: 'Thank you' });
        await reply('On my way');
        await sleep(3000);
        assert(isShown(), 'the new notification is gone');
    },
    async offline() {
        await arm();
        await kill();
        // Not airplane mode, it can leave Wi-Fi on. adb reverse goes on working, so only WorkManager holds the request back.
        shell('svc wifi disable; svc data disable');
        try {
            await until('no network', 30, isOffline);
            await tap('I am OK');
            await sleep(8000);
            assert(!answers().length, 'sent without a network');
            await kill();
        } finally {
            shell('svc wifi enable; svc data enable');
        }
        const online = Date.now();
        await verify(await expectAnswer('ACT_OK', 120), 'sent');
        return `sent ${answers()[0].at - online} ms after the network was switched on`;
    },
    async retry() {
        await arm();
        await call(['script', { statuses: [503, 200] }]);
        await kill();
        await tap('I am OK');
        const first = await expectAnswer('ACT_OK');
        const { data } = await server.until('answer', 120, entry => entry.data.attempt === 2);
        equal(data.requestId, first.requestId, 'request id of the second attempt');
        await verify(first, 'sent');
        const [failed, sent] = [1, 2].map(attempt => answers().find(entry => entry.data.attempt === attempt).at);
        return `second attempt after ${sent - failed} ms`;
    },
    /** The app is stopped while it sends. It rests until the user opens it, then the same request comes again. */
    async interrupted() {
        await arm();
        await kill();
        await call(['script', { delay: 10000 }]);
        await tap('I am OK');
        const first = await expectAnswer('ACT_OK');
        shell(`am force-stop ${args.package}`);
        await call(['script', {}]);
        await sleep(3000);
        equal(answers().length, 1, 'requests before the next start');
        launch('listen');
        const again = await until('the request again', 60, () => answers()[1]);
        equal(again.data.requestId, first.requestId, 'request id');
    },
    async closed() {
        await arm();
        await swipeAway();
        await tap('I am OK');
        await expectAnswer('ACT_OK');
        assert(!isInFront(), 'the app was opened');
    },
    /** Settings > Battery > Restricted. */
    async restricted() {
        await arm();
        shell(`cmd appops set ${args.package} RUN_ANY_IN_BACKGROUND ignore`);
        try {
            await kill();
            await tap('I am OK');
            await expectAnswer('ACT_OK');
        } finally {
            shell(`cmd appops set ${args.package} RUN_ANY_IN_BACKGROUND allow`);
        }
    },
    async locked() {
        await arm();
        await kill();
        await onLockScreen(async () => {
            await tap('I am OK', true);
            await expectAnswer('ACT_OK');
            assert(isLocked(), 'the button unlocked the device');
        });
    },
    async needsAuth() {
        await arm({ actions: [{ id: 'ACT_OK', title: 'I am OK', launch: false, needsAuth: true }] });
        await onLockScreen(async () => {
            await tap('I am OK', true);
            await sleep(3000);
            assert(!answers().length, 'sent without the PIN');
            shell(`input text ${PIN}`);
            shell('input keyevent KEYCODE_ENTER');
            await expectAnswer('ACT_OK');
        });
    },
    /** The server asks: neither the message nor the button needs a running app. */
    async push() {
        await armPush();
        const sent = Date.now();
        push({ local_notification: question() });
        await until('notification', 30, isShown);
        const ms = Date.now() - sent;
        await kill();
        await tap('I am OK');
        const answer = await expectAnswer('ACT_OK');
        assert(!isInFront(), 'the app was opened');
        await verify(answer, 'sent');
        return `notification ${ms} ms after the message`;
    },
    async pushOpens() {
        await armPush();
        push({ local_notification: question() });
        await call(['script', { delay: 10000 }]);   // so that the page is there for the http event
        await tap('No, panic!');
        await until('app in front, although the server is slow', 8, isInFront);
        await expectAnswer('ACT_PANIC');
        for (const event of ['ACT_PANIC', 'http']) await server.until('event', 60, entry => entry.data.event === event);
    },
    /** http.actions names only the other button, so this one sends nothing. */
    async pushOnlyOpens() {
        await armPush();
        const { http, ...options } = question();
        push({ local_notification: { ...options, http: { ...http, actions: ['ACT_OK'] } } });
        await tap('No, panic!');
        await until('app in front', 20, isInFront);
        await server.until('event', 60, entry => entry.data.event === 'ACT_PANIC');
        await sleep(3000);
        assert(!answers().length, 'the button sent a request');
    },
    /** Nothing can be sent to this url. It must not get into the log, as in every test, or into the results. */
    async pushInvalidUrl() {
        await armPush();
        push({ local_notification: { ...question(), http: { url: `http://exa mple/?token=${TOKEN}` } } });
        await tap('I am OK');
        await sleep(3000);
        launch('verify');
        const { data } = await server.until('verify', 90);
        equal(data.results.map(({ state, error }) => `${state}: ${error}`).join(), 'failed: invalid url', 'getHttpResults');
        assert(!JSON.stringify(data).includes(TOKEN), 'the token is in the results');
    },
    async pushWhileOpen() {
        await armPush(null);
        push({ local_notification: question() });
        assert(isInFront(), 'the app is not open');
        await tap('I am OK');
        await expectAnswer('ACT_OK');
        for (const event of ['ACT_OK', 'http']) await server.until('event', 10, entry => entry.data.event === event);
        assert(!server.log.some(entry => entry.type === 'message'), 'the push plugin got the message, too');
    },
    async pushClosed() {
        await armPush(swipeAway);
        push({ local_notification: question() });
        await tap('I am OK');
        await expectAnswer('ACT_OK');
        assert(!isInFront(), 'the app was opened');
    },
    /** Nobody answered the question that the app had scheduled, so the server asks again with the same id: one notification. */
    async pushReplaces() {
        await arm();
        await kill();
        const texts = () => nodes().map(node => node.text);
        shell('cmd statusbar expand-notifications');
        await until('question of the app', 30, () => texts().includes('Test of the answer buttons'));
        push({ local_notification: question() });
        const now = await until('question of the server', 30, () => { const all = texts(); return all.includes('Question of the server') && all; });
        assert(!now.includes('Test of the answer buttons'), 'the question of the app is still there');
        await tap('I am OK');
        equal((await expectAnswer('ACT_OK')).body.from, 'server', 'answered question');
    },
    async pushCancel() {
        await armPush();
        push({ local_notification: question() });
        await until('notification', 30, isShown);
        launch('cancel');
        const { data } = await server.until('cancelled', 90);
        equal(data.notification?.text, 'Question of the server', 'get()');
        assert(!data.notification.http, 'http option returned to JavaScript');
        assert(!data.isPresent && !isShown(), 'the notification is still there');
    },
    /** A message without local_notification goes its usual way. */
    async pushOrdinary() {
        await armPush(null);
        push({ hello: 'world' });
        equal((await server.until('message', 30)).data.hello, 'world', 'message in JavaScript');
        assert(!isShown(), 'a notification was shown');
    },
    /** Settings > Force stop: Android delivers nothing until the user opens the app. */
    async pushStopped() {
        await armPush(() => shell(`am force-stop ${args.package}`));
        push({ local_notification: question() });
        await sleep(6000);
        assert(!pid() && !isShown(), 'Android delivered the message');
        return 'nothing arrives, as documented';
    }
};

/** Only with --only: somebody sends the printed message through Google, the test does the rest. */
const onRequest = {
    async pushReal() {
        const { tokens } = await armPush(kill, 'real');
        assert(tokens.fcm, `the app has no FCM token: ${tokens.errors.getToken}`);
        const message = { token: tokens.fcm, android: { priority: 'high', ttl: '600s', data: { local_notification: JSON.stringify(question()) } } };
        console.log(`Send this within 10 minutes: POST https://fcm.googleapis.com/v1/projects/<project>/messages:send\n${JSON.stringify({ message }, null, 2)}`);
        await until('notification', 600, isShown);
        await tap('I am OK');
        await expectAnswer('ACT_OK');
        assert(!isInFront(), 'the app was opened');
    }
};

(async () => {
    fs.mkdirSync(args.out, { recursive: true });
    if (args.app) execFileSync(ADB, [...(args.serial ? ['-s', args.serial] : []), 'install', '--no-incremental', '-r', args.app], { stdio: 'ignore' });
    server = await start();
    for (const port of [8787, 8788]) adb('reverse', `tcp:${port}`, `tcp:${port}`);
    try { shell(`pm grant ${args.package} android.permission.POST_NOTIFICATIONS`); } catch (e) { /* Android 12 and older */ }

    // An emulator that has just started connects a little later, and the page has to load
    await until('network', 60, () => !isOffline());

    let failures = 0;
    for (const [name, test] of Object.entries(args.only.length ? { ...tests, ...onRequest } : tests)) {
        if (args.only.length && !args.only.includes(name)) continue;
        await call(['reset', { test: name }]);
        shell('cmd statusbar collapse');
        const start = Date.now();
        const since = shell('date +%s').trim();
        try {
            const note = await test();
            expectNoTokenInLog(since);
            console.log(`PASS ${name} (${Date.now() - start} ms)${note ? `: ${note}` : ''}`);
        } catch (error) {
            failures++;
            console.log(`FAIL ${name}: ${error.message}${hints(since)}`);
            fs.writeFileSync(path.join(args.out, `${name}.png`), execFileSync(ADB, [...(args.serial ? ['-s', args.serial] : []), 'exec-out', 'screencap', '-p'], { maxBuffer: 1 << 26 }));
        }
    }
    shell('cmd statusbar collapse');
    await server.stop();
    fs.writeFileSync(path.join(args.out, 'server-log.json'), JSON.stringify(server.history, null, 1));
    console.log(failures ? `${failures} FAILED, screenshots and server-log.json in ${args.out}` : 'ALL PASS');
    process.exit(failures ? 1 : 0);
})().catch(error => { console.error(error); process.exit(1); });
