/*
 * Mock of the application server and mailbox of the in-app tests.
 *   control port  POST /<type>   the app reports something, GET /log returns everything so far
 *                 POST /script   {"statuses": [503, 200], "delay": 0} answers of the next requests, the last one repeats
 *                 POST /reset    start of a test: empty log, answer 200
 *                 POST /down, POST /up   close or open the answer port
 *                 POST /push     the driver sends a push with this data (only iOS, where the tests run in another process)
 *   answer port   POST /answer   what a notification button sends. Counts for the test that scheduled the notification,
 *                                see 'armed'. A request that the end of an earlier test interrupted comes again, as it
 *                                should: it is logged as 'earlier' and gets a 200.
 */
const http = require('node:http');

function read(request) {
    return new Promise(resolve => {
        let body = '';
        request.on('data', chunk => { body += chunk; });
        request.on('end', () => { try { resolve(body ? JSON.parse(body) : null); } catch (e) { resolve(body); } });
    });
}

exports.start = async function (port = 8787, push = () => {}) {
    const log = [], history = [];   // history survives a reset
    let statuses = [200], answers = 0, delay = 0, visit = null;
    const add = (type, data, headers) => {
        const entry = { type, at: Date.now(), data, headers };
        history.push(entry);
        if (type !== 'reset') log.push(entry);
    };

    const answer = http.createServer(async (request, response) => {
        const data = await read(request);
        const isCurrent = visit !== null && data?.body?.visit === visit;
        add(isCurrent ? 'answer' : 'earlier', data, request.headers);
        const status = isCurrent ? statuses[Math.min(answers++, statuses.length - 1)] : 200;
        if (isCurrent) await new Promise(resolve => setTimeout(resolve, delay));
        response.writeHead(status);
        response.end();
    });
    const listen = (server, p) => new Promise((resolve, reject) => { server.once('error', reject); server.listen(p, '127.0.0.1', resolve); });
    const down = () => new Promise(resolve => { answer.closeAllConnections(); answer.listening ? answer.close(resolve) : resolve(); });

    const control = http.createServer(async (request, response) => {
        const type = request.url.slice(1);
        const data = await read(request);
        if (type === 'script') { statuses = data.statuses || [200]; delay = data.delay || 0; answers = 0; }
        else if (type === 'reset') { log.length = 0; statuses = [200]; delay = answers = 0; visit = null; add('reset', data); }
        else if (type === 'down') await down();
        else if (type === 'up') { if (!answer.listening) await listen(answer, port + 1); }
        else if (type === 'push') push(data, visit);
        else if (type !== 'log') {
            if (type === 'armed') visit = data.visit;
            add(type, data);
        }
        response.writeHead(200, { 'Content-Type': 'application/json' });
        response.end(JSON.stringify(log));
    });

    await listen(control, port);
    await listen(answer, port + 1);
    return {
        log, history, url: `http://localhost:${port}`, answerUrl: `http://localhost:${port + 1}/answer`,
        async stop() { control.closeAllConnections(); control.close(); await down(); },
        /** Resolves with the first matching entry, rejects after the timeout. */
        async until(type, seconds = 60, match = () => true) {
            for (const end = Date.now() + seconds * 1000; Date.now() < end;) {
                const found = log.find(entry => entry.type === type && match(entry));
                if (found) return found;
                await new Promise(resolve => setTimeout(resolve, 100));
            }
            throw new Error(`no '${type}' within ${seconds} s, got: ${log.map(entry => entry.type).join(', ')}`);
        }
    };
};

if (require.main === module) exports.start(Number(process.argv[2]) || 8787).then(server => console.log(`${server.url}, ${server.answerUrl}`));
