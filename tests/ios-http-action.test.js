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

/** Run one scenario against a server that answers with the given statuses, the last one repeats. */
async function run(scenario, statuses, directory = fs.mkdtempSync(path.join(tmp, 'store-'))) {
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
    const url = `http://127.0.0.1:${server.address().port}/answer`;
    // Nothing listens on the port of a closed server
    if (!statuses.length) await new Promise(resolve => server.close(resolve));

    const output = await new Promise((resolve, reject) => execFile(binary, [url, directory, scenario], { timeout: 30000 },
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
    const second = await run('flush', [200], first.directory);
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

test('iOS http action: a store that cannot be read yet is not overwritten', options, async () => {
    const first = await run('send', [200]);
    const store = path.join(first.directory, 'requests.json');
    fs.chmodSync(store, 0);
    const locked = await run('send', [200], first.directory).finally(() => fs.chmodSync(store, 0o600));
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
