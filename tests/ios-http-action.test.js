const assert = require('node:assert/strict');
const fs = require('node:fs');
const http = require('node:http');
const os = require('node:os');
const path = require('node:path');
const { execFile, spawnSync } = require('node:child_process');
const { before, after, test } = require('node:test');

const supported = process.platform === 'darwin' && spawnSync('xcrun', ['--find', 'clang']).status === 0;
const options = { skip: supported ? false : 'Xcode command line tools are required' };
const root = path.resolve(__dirname, '..');
let tmp, binary;

before(() => {
    if (!supported) return;
    tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'local-notifications-http-'));
    binary = path.join(tmp, 'probe');
    const compile = spawnSync('xcrun', ['clang', '-fobjc-arc', '-fmodules', `-fmodules-cache-path=${path.join(tmp, 'modules')}`,
        '-framework', 'Foundation', '-framework', 'UserNotifications', '-I', path.join(root, 'src/ios'),
        path.join(root, 'src/ios/APPNotificationHttp.m'), path.join(root, 'tests/ios/http-action-probe.m'), '-o', binary], { encoding: 'utf8' });
    assert.equal(compile.status, 0, compile.stderr);
});
after(() => tmp && fs.rmSync(tmp, { recursive: true, force: true }));

/**
 * Run one scenario against a server that answers with the given statuses, the last one repeats.
 * address can change the url of the request. pushed gets this url and returns the custom keys of a push.
 */
async function run(scenario, statuses, { directory = fs.mkdtempSync(path.join(tmp, 'store-')), address = url => url, pushed = () => undefined } = {}) {
    const requests = [];
    const server = http.createServer((request, response) => {
        let body = '';
        request.on('data', chunk => { body += chunk; });
        request.on('end', () => {
            requests.push({ method: request.method, url: request.url, headers: request.headers, body: body && JSON.parse(body) });
            const status = statuses[Math.min(requests.length, statuses.length) - 1];
            response.writeHead(status, status === 302 ? { Location: '/login' } : {});
            response.end();
        });
    });
    await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
    const url = address(`http://127.0.0.1:${server.address().port}/answer`);
    // Nothing listens on the port of a closed server
    if (!statuses.length) await new Promise(resolve => server.close(resolve));

    const output = await new Promise((resolve, reject) => execFile(binary, [url, directory, scenario, JSON.stringify(pushed(url)) || ''], { timeout: 30000 },
        (error, stdout, stderr) => error ? reject(new Error(`${error.message}\n${stderr}`)) : resolve(JSON.parse(stdout))));
    if (statuses.length) { server.closeAllConnections(); server.close(); }
    const store = path.join(directory, 'requests.json');
    return { ...output, requests, directory, get stored() { return fs.existsSync(store) ? fs.readFileSync(store, 'utf8') : ''; } };
}

test('iOS http action: sends the answer, completes once and forgets the token', options, async () => {
    const { completions, results, requests, stored, early } = await run('send', [200]);
    assert.equal(completions, 1);
    assert.equal(early, 1, 'kept for a plugin instance that starts later');
    assert.equal(requests.length, 1);
    const [{ method, headers, body }] = requests;
    assert.equal(method, 'POST');
    assert.match(headers['content-type'], /^application\/json/);
    assert.equal(headers.authorization, 'Bearer secret');
    assert.equal(headers['idempotency-key'], body.requestId);
    assert.deepEqual({ action: body.action, notification: body.notification, body: body.body, attempt: body.attempt, platform: body.platform },
        { action: 'ACT_OK', notification: 101, body: { visit: 7 }, attempt: 1, platform: 'iOS' });
    assert.ok(Math.abs(Date.now() - body.tappedAt) < 30000);
    assert.equal(results.length, 1);
    assert.deepEqual([results[0].state, results[0].status, results[0].attempts, results[0].requestId], ['sent', 200, 1, body.requestId]);
    assert.doesNotMatch(JSON.stringify(results) + stored, /secret|127\.0\.0\.1|visit/);
});

test('iOS http action: retries a temporary error with the same request id', options, async () => {
    const { completions, results, requests } = await run('send', [503, 200]);
    assert.equal(completions, 1);
    assert.deepEqual(requests.map(r => r.body.attempt), [1, 2]);
    assert.equal(new Set(requests.map(r => r.headers['idempotency-key'])).size, 1);
    assert.equal(results[0].state, 'sent');
});

test('iOS http action: gives up on a permanent error and does not follow a redirect', options, async () => {
    for (const status of [400, 401, 302]) {
        const { completions, results, requests } = await run('send', [status]);
        assert.equal(completions, 1);
        assert.deepEqual(requests.map(r => r.url), ['/answer']);
        assert.deepEqual([results[0].state, results[0].status], ['failed', status]);
    }
});

test('iOS http action: without a server the request stays pending and the next start sends it', options, async () => {
    const first = await run('send', []);
    assert.equal(first.completions, 1);
    assert.equal(first.results[0].state, 'pending');
    assert.match(first.results[0].error, /NSURLErrorDomain/);
    assert.match(first.stored, /secret/, 'needed for the next attempt');

    // The stored url points to the closed server, move it to the new one
    const store = path.join(first.directory, 'requests.json');
    const requestId = first.results[0].requestId;
    const relay = http.createServer((request, response) => { relay.ids.push(request.headers['idempotency-key']); request.resume(); response.end(); });
    relay.ids = [];
    await new Promise(resolve => relay.listen(0, '127.0.0.1', resolve));
    fs.writeFileSync(store, first.stored.replace(/127\.0\.0\.1:\d+/, `127.0.0.1:${relay.address().port}`));
    const second = await run('flush', [200], { directory: first.directory });
    relay.closeAllConnections();
    relay.close();
    assert.deepEqual(relay.ids, [requestId]);
    assert.equal(second.results[0].state, 'sent');
    assert.doesNotMatch(second.stored, /secret/);
});

test('iOS http action: a server that stays down gets one more attempt from the system', options, async () => {
    const { completions, results, requests } = await run('send', [503]);
    assert.equal(completions, 1);
    // At 0 and 2 s directly, at 4 s the time is over; the last one is the background upload
    assert.deepEqual(requests.map(r => r.body.attempt), [1, 2, 3, 4].slice(0, requests.length));
    assert.ok(requests.length >= 3, `${requests.length} requests`);
    assert.equal(results[0].state, 'pending');
});

test('iOS http action: knows what became of a background upload', options, async () => {
    // The system corrects these addresses, which must not look like a redirect
    const addresses = [url => url, url => url.replace('/answer', ''), url => url.replace('/answer', '?token=1'), url => url.replace('http://127.0.0.1', 'HTTP://LOCALHOST')];
    await Promise.all(addresses.map(async address => {
        const { completions, results, requests } = await run('handover', [503, 200], { address });
        assert.deepEqual([completions, requests.length, results[0].state, results[0].status], [1, 2, 'sent', 200], address('http://127.0.0.1/answer'));
    }));
    const redirected = await run('handover', [503, 302, 200]);
    assert.equal(redirected.requests.at(-1).url, '/login');
    assert.deepEqual([redirected.results[0].state, redirected.results[0].status], ['failed', 302]);
});

test('iOS http action: an answer before the first unlock of the phone is not lost while the app lives', options, async () => {
    // Sent when the user opens the app, or before that by the system
    await Promise.all([[503, 503, 200], [503, 200]].map(async statuses => {
        const first = await run('send', [200]);
        fs.chmodSync(path.join(first.directory, 'requests.json'), 0);
        const { completions, results, requests, stored } = await run('unlock', statuses, { directory: first.directory });
        assert.deepEqual([completions, requests.length, results.map(result => result.state)], [1, statuses.length, ['sent', 'sent']]);
        assert.equal(JSON.parse(stored).length, 2);
        assert.doesNotMatch(stored, /secret/);
    }));
});

test('iOS http action: a store that cannot be read yet is not overwritten', options, async () => {
    const first = await run('send', [200]);
    const store = path.join(first.directory, 'requests.json');
    fs.chmodSync(store, 0);
    const locked = await run('send', [200], { directory: first.directory }).finally(() => fs.chmodSync(store, 0o600));
    assert.deepEqual([locked.completions, locked.requests.length, locked.results.length], [1, 1, 0], 'sent although it cannot be stored');
    assert.equal(fs.readFileSync(store, 'utf8'), first.stored);
});

test('iOS http action: expired requests, other buttons, a plain click and foreign notifications send nothing', options, async () => {
    const expired = await run('expired', [200]);
    assert.deepEqual([expired.requests.length, expired.completions, expired.results[0].state, expired.results[0].error], [0, 1, 'failed', 'expired']);
    for (const scenario of ['filtered', 'click', 'plain']) {
        const { requests, completions, results, forwarded } = await run(scenario, [200]);
        assert.deepEqual([scenario, requests.length, completions, results.length, forwarded], [scenario, 0, 1, 0, 0]);
    }
    const foreign = await run('foreign', [200]);
    assert.deepEqual([foreign.requests.length, foreign.completions, foreign.forwarded, foreign.early], [0, 1, 1, 0]);
});

const push = (pushed, statuses = [200]) => run('push', statuses, { pushed });
const question = (url, http) => ({ id: 101, actions: 'ARE_YOU_OK', http: { url, headers: { Authorization: 'Bearer secret', 'X-N': 5 }, body: { visit: 7 }, ...http } });

test('iOS http action: a push of the server answers like a scheduled notification', options, async () => {
    // FCM only transports strings, Apple also takes the object. A token often ends with a line break, for example from a Base64 encoder
    const http = { headers: { Authorization: 'Bearer secret\n', 'X-N': 5 } };
    await Promise.all([JSON.stringify, value => value].map(async pack => {
        const { completions, forwarded, early, results, requests, stored } = await push(url => ({ local_notification: pack(question(url, http)) }), [503, 200]);
        assert.deepEqual([completions, forwarded, early, requests.length], [1, 0, 1, 2]);
        const [{ method, headers, body }] = requests;
        assert.deepEqual([method, headers.authorization, headers['x-n'], headers['idempotency-key']], ['POST', 'Bearer secret', '5', body.requestId]);
        assert.deepEqual([body.notification, body.action, body.body, body.platform], [101, 'ACT_OK', { visit: 7 }, 'iOS']);
        assert.deepEqual([results[0].state, results[0].notification, results[0].attempts], ['sent', 101, 2]);
        assert.doesNotMatch(JSON.stringify(results) + stored, /secret|127\.0\.0\.1|visit/);
    }));
});

test('iOS http action: null in a push counts as missing', options, async () => {
    const nothing = { method: null, headers: null, body: null, actions: null, expiresAt: null };
    const { requests, results } = await push(url => ({ local_notification: JSON.stringify({ ...question(url, nothing), silent: null }) }));
    assert.deepEqual([requests.length, requests[0].method, 'body' in requests[0].body, results[0].state], [1, 'POST', false, 'sent']);
});

test('iOS http action: a push that is not meant for this plugin goes on to the push plugin', options, async () => {
    const others = [{}, { http: '{}' }, { meta: { plugin: 'cordova-plugin-local-notification' }, id: 101 }, { local_notification: 'broken {' },
        { local_notification: '[]' }, { local_notification: null }, { local_notification: 5 }, { local_notification: '{"title":"no id"}' }, { local_notification: { id: '101' } }];
    await Promise.all(others.map(async other => {
        const { completions, forwarded, early, results, requests } = await push(() => other);
        assert.deepEqual([completions, forwarded, early, results.length, requests.length], [1, 1, 0, 0, 0], JSON.stringify(other));
    }));
});

test('iOS http action: a push without a usable request sends nothing and does not try again', options, async () => {
    const { completions, forwarded, results } = await push(() => ({ local_notification: { id: 101 } }));
    assert.deepEqual([completions, forwarded, results.length], [1, 0, 0]);
    const requests = [[{ url: null }, 'invalid url'], [{ url: 5 }, 'invalid url'], [{ url: '/relative' }, 'invalid url'], [{ url: 'ftp://127.0.0.1/' }, 'invalid url'],
        [{ method: 'GET' }, 'invalid method'], [{ method: 5 }, 'invalid method'], [{ headers: { Authorization: 'Bearer secret\nX' } }, 'invalid header Authorization']];
    await Promise.all(requests.map(async ([http, error]) => {
        const invalid = await push(url => ({ local_notification: question(url, http) }));
        assert.deepEqual([invalid.completions, invalid.requests.length, invalid.results[0].state, invalid.results[0].error], [1, 0, 'failed', error], JSON.stringify(http));
        assert.doesNotMatch(invalid.stored, /secret/);
    }));
});
