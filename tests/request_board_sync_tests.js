#!/usr/bin/env node
// Runs .github/scripts/request-board-sync.js (the "Request board sync"
// workflow) against in-memory stand-ins for the GitHub issues API and the
// request board: what each board status does to its issue, that repeated runs
// settle, and that request text can't ping, link or hide anything.
'use strict';

const sync = require('../.github/scripts/request-board-sync.js');

let failures = 0;
async function test(name, body) {
    try {
        await body();
        console.log(`ok - ${name}`);
    } catch (error) {
        failures++;
        console.error(`FAIL - ${name}: ${error.message}`);
    }
}
function requireThat(ok, message) { if (!ok) throw new Error(message); }
function requireEqual(actual, expected, message) {
    const a = JSON.stringify(actual);
    const e = JSON.stringify(expected);
    if (a !== e) throw new Error(`${message}: expected ${e}, got ${a}`);
}

const ICPRYDE = { id: 89598, name: 'iCpryde', role: 'administrator' };
const JORDAN = { id: 88881, name: 'Jordan Earle', role: 'administrator' };
const KEY = 'test-key';
const ISSUE_URL = 'https://github.com/Apollo-Reborn/Apollo-Reborn/issues/';
const ZWSP = '\u200b';

function request(number, status, extra = {}) {
    return {
        number,
        title: `Request ${number}`,
        description: 'Please add this.',
        votesCount: 6,
        status,
        response: status === 'open' ? null : { text: '', respondedAt: '2026-12-01T10:00:00.5Z', user: ICPRYDE },
        ...extra,
    };
}

// GitHub and the board, sharing one clock so "set after it closed" is real.
function harness({ posts = [], issues = [], failBoard, failGitHub } = {}) {
    const h = { posts, issues, comments: {}, calls: [], boardCalls: [], logs: [], warnings: [], failed: [], failBoard, failGitHub };
    let clock = Date.parse('2026-12-10T00:00:00Z');
    h.now = () => new Date(clock += 60000).toISOString();
    let nextNumber = 2000;
    const find = (number) => h.issues.find((issue) => issue.number === number);
    const names = (issue) => issue.labels.map((label) => label.name);

    const endpoints = {
        listForRepo: () => { throw new Error('use paginate'); },
        async createLabel({ name }) {
            if (name === 'planned') throw Object.assign(new Error('already_exists'), { status: 422 });
        },
        async create({ title, body, labels }) {
            const number = nextNumber++;
            const issue = {
                number, title, body, state: 'open', state_reason: null, closed_at: null, labels: labels.map((name) => ({ name })),
                assignees: [], user: { login: sync.BOT, type: 'Bot' }, author_association: 'NONE', html_url: ISSUE_URL + number,
            };
            h.issues.push(issue);
            return { data: { ...issue } };
        },
        async addAssignees({ issue_number, assignees }) { find(issue_number).assignees.push(...assignees); },
        async addLabels({ issue_number, labels }) {
            const issue = find(issue_number);
            for (const name of labels) if (!names(issue).includes(name)) issue.labels.push({ name });
        },
        async removeLabel({ issue_number, name }) {
            const issue = find(issue_number);
            if (!names(issue).includes(name)) throw Object.assign(new Error('Label does not exist'), { status: 404 });
            issue.labels = issue.labels.filter((label) => label.name !== name);
        },
        async update({ issue_number, state, state_reason }) {
            Object.assign(find(issue_number), { state, state_reason: state_reason || 'reopened', closed_at: state === 'closed' ? h.now() : null });
        },
        async createComment() {},
    };
    const issuesApi = {};
    for (const [name, endpoint] of Object.entries(endpoints)) {
        issuesApi[name] = async (args) => {
            const status = h.failGitHub && h.failGitHub(name, args);
            if (status) throw Object.assign(new Error('GitHub said no'), { status });
            if (name !== 'createLabel') h.calls.push([name, args.issue_number || args.title]);
            return endpoint(args);
        };
    }

    async function fetch(url, { method, headers, body }) {
        const path = url.slice(sync.BOARD.length);
        requireThat(url.startsWith(`${sync.BOARD}/api/v1/`), `unexpected host ${url}`);
        const failure = h.failBoard && h.failBoard(method, path);
        if (failure instanceof Error) throw failure;
        if (failure) return { ok: false, status: failure, text: async () => '<html>error</html>' };
        const reply = (data) => ({ ok: true, status: 200, text: async () => JSON.stringify(data) });
        if (method === 'GET') requireThat(!headers.Authorization, 'the key is only sent when writing');
        else {
            requireEqual(headers.Authorization, `Bearer ${KEY}`, 'authorization');
            h.boardCalls.push([method, path, JSON.parse(body)]);
        }
        if (path.startsWith('/api/v1/posts?')) {
            requireThat(path.includes('limit=all') && path.includes('duplicate'), `asks for every request: ${path}`);
            return reply(h.posts);
        }
        const [, number, what] = /^\/api\/v1\/posts\/(\d+)\/(\w+)$/.exec(path);
        const comments = (h.comments[number] = h.comments[number] || []);
        if (what === 'comments' && method === 'GET') return reply(comments);
        if (what === 'comments') comments.push({ content: JSON.parse(body).content });
        if (what === 'status') h.setStatus(Number(number), JSON.parse(body).status);
        return reply({});
    }

    h.setStatus = (number, status, user = ICPRYDE) => {
        const post = h.posts.find((candidate) => candidate.number === number);
        Object.assign(post, { status, response: { text: '', respondedAt: h.now(), user } });
    };
    h.closeByHand = (number, state_reason) => Object.assign(find(number), { state: 'closed', state_reason, closed_at: h.now() });
    h.run = async (options = {}) => {
        h.calls = [];
        h.boardCalls = [];
        h.logs = [];
        h.warnings = [];
        h.failed = [];
        await sync.run({
            github: { rest: { issues: issuesApi }, paginate: async () => structuredClone(h.issues) },
            context: { repo: { owner: 'Apollo-Reborn', repo: 'Apollo-Reborn' } },
            core: { info: (m) => h.logs.push(m), warning: (m) => h.warnings.push(m), setFailed: (m) => h.failed.push(m) },
            fetch,
            ...options,
        });
        return h;
    };
    h.writes = () => h.calls.map(([name]) => name);
    h.labels = (number) => names(find(number));
    h.issue = find;
    return h;
}

function trackedIssue(number, post, extra = {}) {
    return {
        number, title: 'x', body: `**Request:** ${sync.BOARD}/posts/${post}`, state: 'open', state_reason: null, closed_at: null,
        labels: [{ name: 'enhancement' }, { name: 'planned' }], assignees: [], user: { login: sync.BOT, type: 'Bot' },
        author_association: 'NONE', html_url: ISSUE_URL + number, ...extra,
    };
}

async function requireSettled(h, options) {
    await h.run(options);
    requireEqual([h.calls, h.boardCalls, h.failed], [[], [], []], 'a second run changes nothing');
}

async function flowTests() {
    await test('planned and started requests get an issue, the rest do not', async () => {
        const h = await harness({
            posts: [request(18, 'started', { response: { respondedAt: '2026-07-15T01:19:28Z', user: JORDAN } }), request(3, 'planned'),
                request(4, 'open'), request(5, 'completed'), request(6, 'declined'), request(7, 'duplicate')],
        }).run();
        requireEqual(h.issues.map((i) => [i.title, h.labels(i.number), i.assignees]), [
            ['[Feature]: Request 3', ['enhancement', 'planned'], ['icpryde']],
            ['[Feature]: Request 18', ['enhancement', 'in progress'], ['jordanearle']],
        ], 'issues, oldest request first');
        requireEqual(h.boardCalls, [], 'the board is not touched without a key');
        await requireSettled(h);
    });

    await test('someone not in the team list just is not assigned', async () => {
        const h = await harness({ posts: [request(1, 'planned', { response: { respondedAt: '2026-12-01T00:00:00Z', user: { id: 1 } } }), request(2, 'planned', { response: undefined })] }).run();
        requireEqual([h.issues.map((i) => i.assignees), h.failed], [[[], []], []], 'no assignees');
    });

    await test('planned to started swaps the label and adds whoever started it', async () => {
        const h = await harness({ posts: [request(1, 'planned')] }).run();
        h.setStatus(1, 'started', JORDAN);
        await h.run();
        requireEqual([h.labels(2000), h.issue(2000).assignees], [['enhancement', 'in progress'], ['icpryde', 'jordanearle']], 'issue');
        await requireSettled(h);
    });

    for (const [status, reason] of [['completed', 'completed'], ['declined', 'not_planned'], ['duplicate', 'not_planned'], ['open', 'not_planned']]) {
        await test(`${status} on the board closes the issue as ${reason}`, async () => {
            const h = await harness({ posts: [request(1, 'started')] }).run();
            h.setStatus(1, status);
            await h.run();
            requireEqual([h.issue(2000).state, h.issue(2000).state_reason, h.labels(2000)], ['closed', reason, ['enhancement']], 'issue');
            requireEqual(h.writes(), ['update', 'createComment', 'removeLabel'], 'closes before commenting');
            await requireSettled(h);
        });
    }

    await test('an issue a maintainer reopens after that stays open', async () => {
        const h = await harness({ posts: [request(1, 'started')] }).run();
        h.setStatus(1, 'completed');
        await h.run();
        Object.assign(h.issue(2000), { state: 'open', state_reason: 'reopened', closed_at: null });
        await requireSettled(h);
        requireEqual(h.issue(2000).state, 'open', 'state');
    });

    await test('planning it again reopens the same issue', async () => {
        const h = await harness({ posts: [request(1, 'planned')] }).run();
        h.setStatus(1, 'declined');
        await h.run();
        h.setStatus(1, 'started');
        await h.run();
        requireEqual([h.issues.length, h.issue(2000).state, h.labels(2000)], [1, 'open', ['enhancement', 'in progress']], 'issue');
        await requireSettled(h);
    });

    await test('a merged PR completes the request, with a key', async () => {
        const h = await harness({ posts: [request(1, 'started')] }).run({ boardKey: KEY });
        h.closeByHand(2000, 'completed');
        await h.run({ boardKey: KEY });
        requireEqual(h.boardCalls, [['PUT', '/api/v1/posts/1/status', { status: 'completed', text: 'Coming in the next update.' }]], 'board');
        requireEqual([h.posts[0].status, h.labels(2000)], ['completed', ['enhancement']], 'after');
        await requireSettled(h, { boardKey: KEY });
    });

    await test('a merged PR without a key leaves the board alone and does not reopen', async () => {
        const h = await harness({ posts: [request(1, 'started')] }).run();
        h.closeByHand(2000, 'completed');
        await h.run();
        requireEqual([h.failed, h.boardCalls, h.issue(2000).state, h.posts[0].status, h.labels(2000)], [[], [], 'closed', 'started', ['enhancement']], 'state');
        await requireSettled(h);
    });

    for (const reason of ['not_planned', 'duplicate']) {
        await test(`an issue closed by hand as ${reason} leaves the request as it is`, async () => {
            const h = await harness({ posts: [request(1, 'planned')] }).run({ boardKey: KEY });
            h.closeByHand(2000, reason);
            await h.run({ boardKey: KEY });
            requireEqual([h.boardCalls, h.posts[0].status, h.issues.length, h.labels(2000)], [[], 'planned', 1, ['enhancement']], 'state');
            await requireSettled(h, { boardKey: KEY });
        });
    }

    await test('the link is posted on the request once, also for issues from before the key', async () => {
        const h = await harness({ posts: [request(1, 'planned')] }).run();
        // Not the same issue: 20001 starts with 2000.
        h.comments[1] = [{ content: `See ${ISSUE_URL}20001` }];
        await h.run({ boardKey: KEY });
        requireEqual(h.boardCalls, [['POST', '/api/v1/posts/1/comments', { content: `You can follow the work on this on GitHub: ${ISSUE_URL}2000` }]], 'board');
        await requireSettled(h, { boardKey: KEY });
        h.comments[1] = [{ content: `Tracked in [the issue](${ISSUE_URL}2000).` }];
        await requireSettled(h, { boardKey: KEY });
        h.comments[1] = [{ content: `Tracked in ${ISSUE_URL}2000.` }];
        await requireSettled(h, { boardKey: KEY });
    });

    await test("a maintainer's own issue is picked up instead of duplicated", async () => {
        const own = trackedIssue(700, 1, { user: { login: 'icpryde' }, author_association: 'COLLABORATOR', labels: [], body: 'My plan.\r\n\r\nRequest: https://request.apolloreborn.app/posts/1/some-slug\r\n' });
        const h = await harness({ posts: [request(1, 'started')], issues: [own] }).run();
        requireEqual([h.issues.length, h.labels(700)], [1, ['in progress']], 'issues');
        await requireSettled(h);
    });

    await test('an untracked maintainer issue is not closed by a finished request', async () => {
        const own = trackedIssue(700, 1, { user: { login: 'icpryde' }, author_association: 'COLLABORATOR', labels: [] });
        await requireSettled(harness({ posts: [request(1, 'completed')], issues: [own] }));
    });

    await test("nobody else's issue or a PR can claim a request", async () => {
        const claims = [
            trackedIssue(701, 1, { user: { login: 'someone' }, author_association: 'NONE' }),
            trackedIssue(702, 1, { user: { login: 'someone' }, author_association: 'CONTRIBUTOR' }),
            trackedIssue(703, 1, { user: { login: 'apollo-reborn-reporter[bot]', type: 'Bot' } }),
            trackedIssue(704, 1, { user: { login: 'icpryde' }, author_association: 'COLLABORATOR', pull_request: {} }),
        ];
        const h = await harness({ posts: [request(1, 'planned')], issues: claims }).run();
        requireEqual(h.writes(), ['create', 'addAssignees'], 'its own issue');
    });

    await test('an open issue wins over closed ones, then the newest', async () => {
        const pick = (...issues) => sync.issuesByRequest(issues).get(1).number;
        const closed = { state: 'closed' };
        requireEqual(pick(trackedIssue(5, 1), trackedIssue(9, 1, closed)), 5, 'open first');
        requireEqual(pick(trackedIssue(9, 1, closed), trackedIssue(5, 1)), 5, 'open last');
        requireEqual(pick(trackedIssue(5, 1, closed), trackedIssue(9, 1, closed), trackedIssue(7, 1, closed)), 9, 'newest');
    });

    await test('no more than the limit at once, and the next run carries on', async () => {
        const posts = Array.from({ length: sync.MAX_NEW_ISSUES + 3 }, (_, i) => request(i + 1, 'planned'));
        const h = await harness({ posts }).run();
        requireEqual([h.issues.length, h.warnings.length], [sync.MAX_NEW_ISSUES, 3], 'first run');
        await h.run();
        requireEqual(h.issues.length, posts.length, 'second run');
        await requireSettled(h);
    });

    await test('a dry run changes nothing and says what it would do', async () => {
        const h = harness({
            posts: [request(1, 'planned'), request(2, 'started'), request(3, 'declined'), request(4, 'started'), request(5, 'planned')],
            issues: [trackedIssue(12, 2), trackedIssue(13, 3), trackedIssue(14, 4, { state: 'closed', state_reason: 'completed', closed_at: '2026-12-09T00:00:00Z' }),
                trackedIssue(15, 5, { state: 'closed', state_reason: 'not_planned', closed_at: '2026-01-01T00:00:00Z' })],
        });
        await h.run({ dryRun: true, boardKey: KEY });
        requireEqual([h.calls, h.boardCalls], [[], []], 'writes');
        for (const wanted of ['open an issue for request 1', 'label #12 "in progress"', 'take "planned" off #12', 'link #12 on request 2', 'close #13', 'mark request 4 Completed', 'reopen #15']) {
            requireThat(h.logs.some((line) => line.startsWith(`[dry run] would ${wanted}`)), `logs ${wanted}`);
        }
    });
}

async function failureTests() {
    const down = new TypeError('fetch failed');
    for (const [name, failure, warns] of [['unreachable', down, true], ['502', 502, true], ['429', 429, true], ['404', 404, false]]) {
        await test(`board ${name}: ${warns ? 'warns' : 'fails'}, and touches nothing`, async () => {
            const h = await harness({ posts: [], issues: [trackedIssue(12, 2)], failBoard: () => failure }).run();
            requireEqual([h.warnings.length, h.failed.length, h.calls], [warns ? 1 : 0, warns ? 0 : 1, []], 'result');
        });
    }

    await test('a reply that is not a list of requests fails instead of being read as empty', async () => {
        for (const posts of [{}, null, [{ number: 1 }], [request(1, 'archived')]]) {
            const h = await harness({ posts, issues: [trackedIssue(12, 2)] }).run();
            requireEqual([h.failed.length, h.calls], [1, []], 'result');
        }
    });

    await test('one request failing does not stop the others', async () => {
        const h = await harness({ posts: [request(1, 'planned'), request(2, 'planned')], failGitHub: (name, args) => name === 'create' && args.title.endsWith(' 1') && 403 }).run();
        requireEqual([h.issues.map((i) => i.title), h.failed], [['[Feature]: Request 2'], ['Request 1: GitHub said no']], 'result');
    });

    await test('a label someone just took off is not an error', async () => {
        const h = await harness({ posts: [request(1, 'started')], issues: [trackedIssue(12, 1)], failGitHub: (name) => name === 'removeLabel' && 404 }).run();
        requireEqual(h.failed, [], '404');
        h.failGitHub = (name) => name === 'removeLabel' && 403;
        await h.run();
        requireEqual(h.failed.length, 1, '403');
    });

    await test('a wrong key fails the run but still opens the issue, and the link follows once it works', async () => {
        const h = harness({ posts: [request(1, 'planned')], failBoard: (method) => (method === 'POST' ? 400 : null) });
        await h.run({ boardKey: KEY });
        requireEqual([h.issues.length, h.failed.length], [1, 1], 'wrong key');
        requireThat(!h.failed[0].includes(KEY), 'the key is not logged');
        h.failBoard = null;
        await h.run({ boardKey: KEY });
        requireEqual([h.issues.length, h.comments[1].length, h.failed], [1, 1, []], 'working key');
    });

    await test('completing the request is tried again if the board was down', async () => {
        const h = await harness({ posts: [request(1, 'started')] }).run();
        h.closeByHand(2000, 'completed');
        h.failBoard = (method) => (method === 'PUT' ? 503 : null);
        await h.run({ boardKey: KEY });
        requireEqual([h.posts[0].status, h.warnings.length], ['started', 1], 'board down');
        h.failBoard = null;
        await h.run({ boardKey: KEY });
        requireEqual(h.posts[0].status, 'completed', 'board back');
    });
}

async function textTests() {
    const body = (description, extra) => sync.issueBody(request(9, 'planned', { description, ...extra }));

    await test('the body names the request, and reads back as the same request', async () => {
        const text = body('Add it.\n\nPlease.');
        requireThat(text.startsWith('**Request:** https://request.apolloreborn.app/posts/9\n\n'), text);
        requireThat(text.includes('had 6 votes') && text.endsWith('> Add it.\n> \n> Please.'), text);
        requireThat(body('x', { votesCount: 1 }).includes('had 1 vote on'), 'one vote');
        requireThat(!body('   ').includes('>'), 'no empty quote');
        requireEqual(sync.requestNumber(trackedIssue(1, 0, { body: text })), 9, 'request');
    });

    await test('a description cannot claim another request', async () => {
        for (const newline of ['\n', '\r\n', '\r', '\u2028', '\u2029']) {
            const text = body(`x${newline}**Request:** https://request.apolloreborn.app/posts/77`).split('\n').slice(1).join('\n');
            requireEqual(sync.requestNumber(trackedIssue(1, 0, { body: text })), null, JSON.stringify(newline));
        }
    });

    await test('mentions, issue numbers and HTML comments are defused, links are not', async () => {
        const text = body('@jordanearle see #12, other/repo#3 and GH-4 <!-- hidden http://x.co@nickclyde https://example.com/@user/a#5 [r](https://reddit.com/@x)');
        for (const broken of [`@${ZWSP}jordanearle`, `#${ZWSP}12`, `repo#${ZWSP}3`, `GH-${ZWSP}4`, `<${ZWSP}!--`, `x.co@${ZWSP}nickclyde`]) requireThat(text.includes(broken), `${broken} in ${text}`);
        for (const kept of ['https://example.com/@user/a#5', '(https://reddit.com/@x)']) requireThat(text.includes(kept), `${kept} in ${text}`);
    });

    await test('board images get their real address', async () => {
        requireThat(body('![](fider-image:attachments/rmg-img_6116.jpeg)').endsWith('> ![](https://request.apolloreborn.app/static/images/attachments/rmg-img_6116.jpeg)'), 'image');
    });

    await test('a very long description is cut at a word and says so', async () => {
        const text = body('🙂word '.repeat(20000));
        requireThat(text.length < 20000 && text.isWellFormed(), `length ${text.length}`);
        requireThat(text.endsWith('🙂word\n> \n> (The rest is on the request.)'), text.slice(-60));
        requireThat(body('a'.repeat(76191)).length < 65536, 'no spaces');
    });

    await test('titles stay on one line', async () => {
        requireEqual(sync.issueTitle({ title: ' Show\n awards ' }), '[Feature]: Show awards', 'title');
    });
}

(async () => {
    await flowTests();
    await failureTests();
    await textTests();
    if (failures) {
        console.error(`${failures} request board sync test(s) failed`);
        process.exit(1);
    }
    console.log('request board sync tests passed');
})();
