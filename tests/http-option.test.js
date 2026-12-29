const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const invalidUrls = require('./invalid-urls');

function load(platform) {
    const plugin = {}, calls = [], logs = [];
    const log = (...args) => logs.push(args.map(String).join(' '));
    vm.runInNewContext(fs.readFileSync(path.join(__dirname, '../www/local-notification.js'), 'utf8'), {
        exports: plugin, window: {}, device: { platform }, console: { log, warn: log, error: log },
        require(name) {
            if (name === 'cordova/channel') return new Proxy({}, { get: () => ({ subscribe() {} }) });
            assert.equal(name, 'cordova/exec');
            return (success, failure, service, action, args) => {
                calls.push({ action, args });
                if (success) success(action === 'httpResults' ? [{ requestId: 'r', state: 'sent' }] : true);
            };
        }
    });
    plugin._defaults = Object.assign({}, plugin._commonOptions,
        platform === 'Android' ? plugin._androidSpecificOptions : plugin._iOSSpecificOptions);
    return { plugin, calls, logs };
}

const URL = 'https://example.com/answer';

for (const platform of ['Android', 'iOS']) {
    const schedule = async (http) => {
        const { plugin, calls, logs } = load(platform);
        const options = { id: 1, http };
        await plugin.schedule(options);
        return { sent: calls.find(c => c.action === 'schedule').args[0].http, options, logs };
    };

    test(`${platform}: http reaches native code as a string with defaults`, async () => {
        const { sent, options } = await schedule({ url: URL, headers: { Authorization: 'Bearer t', 'X-N': 5 }, body: { a: [1, null] } });
        assert.equal(typeof sent, 'string');
        assert.deepEqual(JSON.parse(sent), {
            url: URL, method: 'POST', headers: { Authorization: 'Bearer t', 'X-N': '5' }, body: { a: [1, null] }
        });
        assert.equal(typeof options.http, 'object', 'the options of the caller stay unchanged');
    });

    test(`${platform}: http takes method, actions and dates of another frame`, async () => {
        const at = 1900000000000;
        const foreignDate = vm.runInNewContext(`new Date(${at})`);
        for (const expiresAt of [at, new Date(at), foreignDate]) {
            const { sent } = await schedule({ url: URL, method: 'put', actions: ['ACT_OK', 7], expiresAt });
            assert.deepEqual(JSON.parse(sent), { url: URL, method: 'PUT', headers: {}, actions: ['ACT_OK', '7'], expiresAt: at });
        }
    });

    test(`${platform}: notifications without http stay as they were`, async () => {
        for (const http of [undefined, null]) assert.equal((await schedule(http)).sent == null, true);
    });

    test(`${platform}: requests that could never be sent are rejected before anything is scheduled`, async () => {
        const invalid = [
            ['http must be an object', 'https://example.com'], ['url', {}], ['url', { url: 5 }], ...invalidUrls.map(url => ['url', { url }]), ['method', { url: URL, method: 'GET' }], ['invalid header', { url: URL, headers: { 'A B': '1' } }],
            ['invalid header', { url: URL, headers: { A: 'x\r\nB: y' } }], ['actions', { url: URL, actions: [] }],
            ['actions', { url: URL, actions: 'ACT_OK' }], ['expiresAt', { url: URL, expiresAt: 'soon' }]
        ];
        for (const [message, http] of invalid) {
            const { plugin, calls } = load(platform);
            await assert.rejects(async () => plugin.schedule({ id: 1, http }), (error) => {
                assert.equal(error.name, 'TypeError');
                assert.match(error.message, new RegExp('^http: .*' + message.replace('http ', '')));
                return true;
            }, JSON.stringify(http));
            assert.equal(calls.some(c => c.action === 'schedule'), false);
        }
    });

    test(`${platform}: every percent-encoded url is accepted`, async () => {
        for (const url of ['https://example.com', 'HTTP://LOCALHOST:8080?x=1', 'http://192.168.1.5/', 'http://[::1]:80/x', 'https://my_host.example.com:8443/a%20b/c.jsp',
            "https://example.com/~a/b;c=1/@d?token=A-b_c.d~%2F+==&x=(1)*!$',:?/"]) {
            assert.equal(JSON.parse((await schedule({ url })).sent).url, url);
        }
    });

    test(`${platform}: the token is never logged`, async () => {
        const { plugin, logs } = load(platform);
        const http = { url: URL, headers: { Authorization: 'Bearer SECRET' } };
        await plugin.schedule({ id: 1, http, unknownOption: 1 });
        await plugin.schedule({ id: 2, http, trigger: { at: 1000 } });   // in the past
        await plugin.update({ id: 1, http });
        assert.ok(logs.length > 0, 'the past trigger is still reported');
        assert.equal(logs.join('\n').includes('SECRET'), false);
    });
}

test('dates of another frame work as triggers', async () => {
    const at = 1900000000000;
    for (const platform of ['Android', 'iOS']) {
        const { plugin, calls } = load(platform);
        await plugin.schedule({ id: 1, trigger: { at: vm.runInNewContext(`new Date(${at})`) } });
        assert.equal(calls.find(c => c.action === 'schedule').args[0].trigger.at, at);
    }
});

test('results are available as a Promise and with callbacks', async () => {
    const { plugin, calls } = load('Android');
    assert.equal((await plugin.getHttpResults())[0].state, 'sent');
    await new Promise(resolve => plugin.getHttpResults(results => { assert.equal(results.length, 1); resolve(); }));
    await plugin.clearHttpResults();
    assert.deepEqual(calls.map(c => c.action), ['httpResults', 'httpResults', 'clearHttpResults']);
});

test("the 'http' event reaches its listeners", () => {
    const { plugin } = load('iOS');
    let received;
    plugin.on('http', result => { received = result; });
    plugin.fireEvent('http', { requestId: 'r', action: 'ACT_OK', state: 'sent' });
    assert.equal(received.action, 'ACT_OK');
});
