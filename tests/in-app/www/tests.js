/*
 * JavaScript tests of cordova-plugin-local-notification that run inside the page of the real app.
 * They do nothing before the app was started once with LN_TESTS, a JSON object:
 *   server  base url of tests/in-app/server.js
 *   suite   'api', 'arm', 'push', 'real', 'cancel', 'verify' or 'listen'; a start by a notification is always 'listen'
 *   host    expected host of the page
 *   ready   CSS selector that proves that the client itself is running
 *   options for 'arm': merged into the notification
 *   update  for 'arm': options of an update() after schedule()
 *   actions for 'arm': other buttons than ACTIONS
 *   regroup for 'arm': buttons that the group gets after the notification was shown
 *   cancelAfter for 'arm': milliseconds until the page cancels the notification
 *   askAgain for 'arm': milliseconds until the page removes the buttons and asks again with another one, under the same id,
 *            and once more after the same time, now with another title in the same group
 *   series  for 'arm': seconds until each further question. As soon as one is shown, the page schedules the next one under the same id
 *   react   for 'arm': text of a new notification that replaces this one as soon as the user has typed an answer
 */
const exec = require('cordova/exec');
const channel = require('cordova/channel');

const GROUP = 'LN_TEST';
const ID = 990101;
// The plugin delivers queued events at deviceready, before the listeners below exist
window.skipLocalNotificationReady = true;

const native = (action, ...args) => new Promise((resolve, reject) => exec(resolve, reject, 'LocalNotificationTests', action, args));
const wait = ms => new Promise(resolve => setTimeout(resolve, ms));

function assert(condition, message) {
    if (!condition) throw new Error(message);
}

function equal(actual, expected, message) {
    const a = JSON.stringify(actual), e = JSON.stringify(expected);
    assert(a === e, message + ': expected ' + e + ', got ' + a);
}

async function rejects(promise, pattern) {
    try {
        await promise;
    } catch (error) {
        assert(pattern.test(String(error)), 'wrong error: ' + error);
        return;
    }
    throw new Error('did not reject');
}

const ACTIONS = [
    { id: 'ACT_OK', title: 'I am OK', launch: false },
    { id: 'ACT_PANIC', title: 'No, panic!', launch: true, ui: 'decline' },
    { id: 'ACT_TEXT', title: 'Reply', type: 'input', emptyText: 'Type here', launch: false }
];

function apiTests(local, config) {
    return {
        async 'runs inside the page of the real client'() {
            equal(location.hostname, config.host, 'host');
            assert(document.querySelector(config.ready), 'client not running, no element ' + config.ready);
        },
        async 'the user allows notifications'() {
            // Shows the system prompt after a fresh install, the test driver taps Allow
            equal(await local.requestPermission(), true, 'requestPermission');
            equal(await local.hasPermission(), true, 'hasPermission');
        },
        async 'hasActions answers for an unknown group'() {
            equal(await local.hasActions('LN_UNKNOWN'), false, 'hasActions');
        },
        async 'groups added at the same time are all kept'() {
            const ids = ['LN_A', 'LN_B', 'LN_C', 'LN_D'];
            await Promise.all(ids.map(id => local.addActions(id, ACTIONS)));
            equal(await Promise.all(ids.map(id => local.hasActions(id))), [true, true, true, true], 'added');
            await Promise.all(ids.map(id => local.removeActions(id)));
            equal(await Promise.all(ids.map(id => local.hasActions(id))), [false, false, false, false], 'removed');
        },
        async 'an invalid http option is rejected'() {
            await rejects(local.schedule({ id: ID, http: { url: '/relative' } }), /TypeError.*url/);
            await rejects(local.schedule({ id: ID, http: { url: config.server, method: 'GET' } }), /TypeError.*method/);
            await rejects(local.schedule({ id: ID, http: { url: config.server, actions: [] } }), /TypeError.*actions/);
            equal(await local.isPresent(ID), false, 'isPresent');
        },
        async 'the http option and its token stay in native code'() {
            const at = Date.now() + 3600000;
            await local.addActions(GROUP, ACTIONS);
            await local.schedule({
                id: ID, title: 'token', actions: GROUP, trigger: { at: at }, data: { a: 1 },
                http: { url: config.server + '/answer', headers: { Authorization: 'Bearer top-secret' }, body: { nested: { nothing: null } } }
            });
            const one = await local.get(ID);
            const all = await local.getAll();
            await local.cancel(ID);
            equal(one.title, 'token', 'title');
            assert(!/top-secret|"http"/.test(JSON.stringify([one, all])), 'http option returned to JavaScript');
        },
        async 'dates and arrays of another frame work, as GWT creates them'() {
            const frame = document.body.appendChild(document.createElement('iframe'));
            const foreign = value => frame.contentWindow.JSON.parse(JSON.stringify(value));
            const at = Date.now() + 3600000;
            try {
                await local.addActions('LN_FRAME', foreign(ACTIONS));
                equal(await local.hasActions('LN_FRAME'), true, 'hasActions');
                const options = foreign({ id: ID, title: 'frame', actions: 'LN_FRAME', trigger: {}, http: { url: config.answer, actions: ['ACT_OK'] } });
                options.trigger.at = options.http.expiresAt = new frame.contentWindow.Date(at);
                await local.schedule(options);
                equal((await local.get(ID)).trigger.at, at, 'trigger.at');
                equal(await local.isScheduled(ID), true, 'isScheduled');
            } finally {
                frame.remove();
                await local.cancel(ID);
                await local.removeActions('LN_FRAME');
            }
        },
        async 'getHttpResults and clearHttpResults'() {
            await local.clearHttpResults();
            equal(await local.getHttpResults(), [], 'results');
        },
        async 'canReceivePush knows whether the server can send a notification'() {
            // make-app.sh adds the plugin in the folder push to every app with this push plugin
            equal(await local.canReceivePush(), cordova.platformId === 'ios' || !!window.FirebasexMessaging, 'canReceivePush');
        }
    };
}

async function runTests(tests) {
    const results = [];
    for (const name of Object.keys(tests)) {
        const start = Date.now();
        let error = null;
        try {
            await Promise.race([tests[name](), wait(20000).then(() => { throw new Error('timeout'); })]);
        } catch (e) {
            error = String(e && e.message || e);
        }
        results.push({ name: name, ok: !error, error: error, ms: Date.now() - start });
    }
    return results;
}

/** The addresses of this installation, for a push that really comes from Google or Apple. */
async function pushTokens() {
    const tokens = { errors: {} };
    const ask = name => new Promise(resolve => window.FirebasexMessaging[name](resolve, error => {
        tokens.errors[name] = error;
        resolve(null);
    }));
    await ask('hasPermission');   // iOS asks Apple for its token only now
    for (let i = 0; i < 30 && !(tokens.fcm && (tokens.apns || cordova.platformId !== 'ios')); i++) {
        if (i) await wait(1000);
        tokens.fcm = await ask('getToken');
        tokens.apns = await ask('getAPNSToken');
    }
    return tokens;
}

async function run(config) {
    const local = cordova.plugins.notification.local;
    const report = (type, data) => native('report', config.server + '/' + type, JSON.stringify(data));
    const events = [];

    // Everything the page gets to see, also what was queued before the listeners existed
    for (const event of ['click', 'clear', 'http'].concat(ACTIONS.map(action => action.id))) {
        local.on(event, (...args) => {
            const data = args[args.length - 1];
            events.push(event);
            report('event', { event: event, data: data, visible: document.visibilityState });
        });
    }
    local.fireQueuedEvents();
    // The other pushes, which this plugin leaves alone
    if (window.FirebasexMessaging) window.FirebasexMessaging.onMessageReceived(data => report('message', data), console.error);

    for (let i = 0; i < 120 && !document.querySelector(config.ready); i++) await wait(500);

    // The app may have been installed over an older one, with the notification of an earlier run. On iOS several can be left
    if (['api', 'arm', 'push', 'real'].includes(config.suite)) await local.cancelAll();

    if (config.suite === 'api') {
        await report('api', { page: location.href, title: document.title, results: await runTests(apiTests(local, config)) });
    }
    if (config.suite === 'arm') {
        await local.clearHttpResults();
        await local.addActions(GROUP, config.actions || ACTIONS);
        if (config.react) local.on('ACT_TEXT', () => local.schedule({ id: ID, title: 'Are you OK?', text: config.react }));
        const visit = Date.now();   // tells the server which test an answer belongs to
        const question = Object.assign({
            id: ID, title: 'Are you OK?', text: 'Test of the answer buttons', actions: GROUP,
            androidChannelId: 'ln_test', androidChannelName: 'Tests', androidChannelImportance: 'IMPORTANCE_HIGH',
            http: { url: config.answer, headers: { Authorization: 'Bearer ' + config.token }, body: { visit: visit } }
        }, config.options);
        if (config.series) {
            const ask = (number, more) => Object.assign(question, more, {
                text: 'Question ' + number, http: Object.assign({}, question.http, { body: { visit: visit, number: number } })
            });
            const rest = config.series.slice();
            ask(1);
            local.on('trigger', async () => {
                if (!rest.length) return;
                await local.schedule(Object.assign({}, ask(question.http.body.number + 1, { trigger: { in: rest.shift(), unit: 'second' } })));
                report('scheduled', { number: question.http.body.number });
            });
        }
        const scheduled = await local.schedule(Object.assign({}, question));
        if (config.update) await local.update(Object.assign({ id: ID }, config.update));
        if (config.regroup) {
            while (!await local.isTriggered(ID)) await wait(100);
            await local.addActions(GROUP, config.regroup);
        }
        await report('armed', { scheduled: scheduled, visit: visit });
        if (config.cancelAfter) {
            await wait(config.cancelAfter);
            await local.cancel(ID);
        }
        if (config.askAgain) {
            await wait(config.askAgain);
            await local.removeActions(GROUP);
            await local.addActions(GROUP + '_2', [{ id: 'ACT_LATER', title: 'Ask me later' }]);
            const again = Object.assign({}, question, { text: 'Second question', actions: GROUP + '_2' });
            await local.schedule(Object.assign({}, again));
            await wait(config.askAgain);
            await local.addActions(GROUP + '_2', [{ id: 'ACT_LATER', title: 'Later' }]);
            await local.schedule(again);
        }
    }
    if (config.suite === 'push' || config.suite === 'real') {
        // What the app does once, so that the server can ask a question later
        await local.clearHttpResults();
        await local.addActions(GROUP, ACTIONS);
        const allowed = await local.requestPermission();
        const tokens = config.suite === 'real' ? await pushTokens() : undefined;
        await report('armed', { allowed: allowed, canReceivePush: await local.canReceivePush(), tokens: tokens, visit: Date.now() });
    }
    if (config.suite === 'cancel') {
        const notification = await local.get(ID), ids = await local.getIds();
        await local.cancel(ID);
        await wait(1000);
        await report('cancelled', { notification: notification, ids: ids, isPresent: await local.isPresent(ID) });
    }
    if (config.suite === 'verify') {
        await wait(1000);
        await report('verify', { results: await local.getHttpResults(), events: events, launchDetails: local.launchDetails || null });
    }
}

channel.deviceready.subscribe(() => {
    native('config').then(({ started, config }) => {
        if (!config) return cordova.plugins.notification.local.fireQueuedEvents();
        return run(Object.assign(JSON.parse(config), started ? {} : { suite: 'listen' }));
    }).catch(error => console.error('LocalNotificationTests: ' + error));
});
