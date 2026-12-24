// Request board sync, run by .github/workflows/request-board-sync.yml.
//
// Feature requests live on the board, https://request.apolloreborn.app (Fider).
// This opens a GitHub issue for each one the team marks Planned or Started, so
// people can see what's being worked on and a PR can say `Closes #123`. Only
// the team can set those statuses. The board stays the source of truth:
//
//   Board says            GitHub issue
//   Planned / Started     opened, or relabelled `planned` / `in progress`
//   anything else         closed (Completed: as completed; Declined, Duplicate
//                         or back to Open: as not planned)
//   Planned / Started,    reopened
//   set after it closed
//
// With a board API key (the FIDER_API_KEY secret) it also updates the board:
// it comments the issue's link on the request, and marks the request Completed
// once its issue is closed as completed. Without the key it never writes there.
//
// An issue belongs to a request through its `Request: <link>` line. That line
// only counts on issues this workflow or a maintainer opened, so a maintainer
// can open the issue by hand and it's picked up instead of duplicated, and
// nobody else can claim a request.
//
// The status label doubles as "this issue still follows the board". It comes
// off when the issue closes, so an issue a maintainer reopens later isn't
// closed again.
'use strict';

const BOARD = 'https://request.apolloreborn.app';
const BOT = 'github-actions[bot]';
const MAINTAINER_ASSOCIATIONS = new Set(['OWNER', 'MEMBER', 'COLLABORATOR']);
const STATUSES = ['open', 'planned', 'started', 'completed', 'declined', 'duplicate'];

// The board statuses that get an issue, and the label each one puts on it.
const STATUS_LABELS = {
    planned: { name: 'planned', color: '1d76db', description: 'Planned on the request board' },
    started: { name: 'in progress', color: 'fbca04', description: 'Being worked on' },
};
const STATUS_LABEL_NAMES = Object.values(STATUS_LABELS).map((label) => label.name);

// Whoever sets the status gets the issue assigned. Board user id (the display
// name can change) to GitHub login; anyone missing just isn't assigned.
const TEAM = {
    88881: 'jordanearle',
    89598: 'icpryde',
    91705: 'nickclyde',
    91735: 'IllIIllIllIllII',
};

// Descriptions on the board can be longer than a GitHub issue allows (65,536).
const MAX_DESCRIPTION = 5000;
// More than this at once means something is wrong; the rest wait for the next run.
const MAX_NEW_ISSUES = 10;

const REQUEST_LINE = /^(?:[-*] )?\**Request:\**[ \t]*<?https:\/\/(?:request\.apolloreborn\.app|apolloreborn\.fider\.io)\/posts\/(\d+)/m;

// ------------------------------------------------------------------ the board

async function boardRequest(fetch, path, { method = 'GET', key, body } = {}) {
    const headers = { Accept: 'application/json' };
    if (key) headers.Authorization = `Bearer ${key}`;
    if (body) headers['Content-Type'] = 'application/json';
    let response;
    let text;
    try {
        response = await fetch(`${BOARD}${path}`, {
            method,
            headers,
            body: body && JSON.stringify(body),
            signal: AbortSignal.timeout(20000),
        });
        text = await response.text();
    } catch (error) {
        throw Object.assign(new Error(`${method} ${path}: ${error.message}`), { temporary: true });
    }
    if (!response.ok) {
        throw Object.assign(new Error(`${method} ${path}: ${response.status} ${text.slice(0, 200)}`),
            { temporary: response.status >= 500 || response.status === 429 });
    }
    return JSON.parse(text);
}

async function listRequests(fetch) {
    const posts = await boardRequest(fetch, `/api/v1/posts?view=recent&limit=all&statuses=${STATUSES.join(',')}`);
    const valid = Array.isArray(posts) && posts.every((post) =>
        Number.isInteger(post.number) && typeof post.title === 'string' && STATUSES.includes(post.status));
    if (!valid) throw new Error('the board returned something other than a list of requests');
    return posts;
}

// ------------------------------------------------------------------ the issue

// Board text is written by the public and gets posted by a bot here, so it
// must not ping people, link itself to unrelated issues or open an HTML comment
// that hides what follows. A zero-width space breaks each of those without
// changing how it reads. Links are left as they are.
function defuse(text) {
    return text.replace(/https?:\/\/[\w.-]+\.[a-z]{2,}(?:[/?#][^\s<>()]*)?|@(?=\w)|#(?=\d)|\bGH-(?=\d)|<(?=!--)/gi,
        (match) => (/^http/i.test(match) ? match : `${match}\u200b`));
}

function quotedDescription(post) {
    let text = String(post.description || '').trim();
    const characters = [...text];
    if (characters.length > MAX_DESCRIPTION) {
        // Cut at a space, so a link or a word isn't left in half.
        text = `${characters.slice(0, MAX_DESCRIPTION).join('').replace(/\s\S*$/, '')}\n\n(The rest is on the request.)`;
    }
    if (!text) return '';
    // Images pasted into a request are stored as fider-image:<path>.
    text = defuse(text.replace(/\]\(fider-image:([\w./-]+)\)/g, `](${BOARD}/static/images/$1)`));
    // Every line quoted, so none of them can pass for the Request line.
    return text.split(/\r\n|[\n\r\u2028\u2029]/).map((line) => `> ${line}`).join('\n');
}

function issueTitle(post) {
    return `[Feature]: ${post.title.replace(/\s+/g, ' ').trim()}`;
}

function issueBody(post) {
    const votes = post.votesCount === 1 ? '1 vote' : `${post.votesCount} votes`;
    return [
        `**Request:** ${BOARD}/posts/${post.number}`,
        '',
        `This request had ${votes} on the board when it was picked up. Vote and discuss it there; this issue tracks the work.`,
        '',
        quotedDescription(post),
    ].join('\n').trim();
}

function labelNames(issue) {
    return (issue.labels || []).map((label) => (typeof label === 'string' ? label : label.name));
}

// The request an issue tracks, or null.
function requestNumber(issue) {
    if (issue.pull_request) return null;
    const trusted = (issue.user && issue.user.login === BOT) || MAINTAINER_ASSOCIATIONS.has(issue.author_association);
    const match = trusted && REQUEST_LINE.exec(issue.body || '');
    return match ? Number(match[1]) : null;
}

// Request number to its issue. If there are several, an open one wins, then
// the newest.
function issuesByRequest(issues) {
    const found = new Map();
    for (const issue of issues) {
        const number = requestNumber(issue);
        if (number === null) continue;
        const other = found.get(number);
        const better = !other || (issue.state !== other.state ? issue.state === 'open' : issue.number > other.number);
        if (better) found.set(number, issue);
    }
    return found;
}

// What one request needs: 'create', 'follow', 'reopen', 'complete', 'close',
// 'untrack' or null.
function decide(post, issue) {
    const active = post.status in STATUS_LABELS;
    if (!issue) return active ? 'create' : null;
    const tracked = labelNames(issue).some((name) => STATUS_LABEL_NAMES.includes(name));
    if (issue.state === 'open') {
        if (active) return 'follow';
        return tracked ? 'close' : null;
    }
    if (active) {
        // The board keeps the time of the last status change.
        const setAt = Date.parse(post.response && post.response.respondedAt);
        if (setAt > Date.parse(issue.closed_at)) return 'reopen';
        if (issue.state_reason === 'completed') return 'complete';
    }
    return tracked ? 'untrack' : null;
}

// ------------------------------------------------------------------- the sync

async function run({ github, context, core, boardKey, dryRun = false, fetch = globalThis.fetch }) {
    const { owner, repo } = context.repo;
    const rest = github.rest.issues;

    // Every change goes through here, so a dry run can't miss one.
    async function change(description, write) {
        core.info(dryRun ? `[dry run] would ${description}` : description);
        return dryRun ? undefined : write();
    }

    const readyLabels = new Set();
    async function ensureLabel(label) {
        if (readyLabels.has(label.name)) return;
        try {
            await rest.createLabel({ owner, repo, ...label });
        } catch (error) {
            if (error.status !== 422) throw error; // 422: it already exists.
        }
        readyLabels.add(label.name);
    }

    async function assign(post, issueNumber) {
        const login = post.response && post.response.user && TEAM[post.response.user.id];
        if (login) await rest.addAssignees({ owner, repo, issue_number: issueNumber, assignees: [login] });
    }

    async function dropLabels(issue, names) {
        for (const name of names) {
            try {
                await rest.removeLabel({ owner, repo, issue_number: issue.number, name });
            } catch (error) {
                if (error.status !== 404) throw error; // 404: already gone.
            }
        }
    }

    function statusLabelsOn(issue) {
        return labelNames(issue).filter((name) => STATUS_LABEL_NAMES.includes(name));
    }

    async function followStatus(post, issue) {
        const label = STATUS_LABELS[post.status];
        const present = statusLabelsOn(issue);
        if (!present.includes(label.name)) {
            await change(`label #${issue.number} "${label.name}"`, async () => {
                await ensureLabel(label);
                await rest.addLabels({ owner, repo, issue_number: issue.number, labels: [label.name] });
                await assign(post, issue.number);
            });
        }
        const stale = present.filter((name) => name !== label.name);
        if (stale.length) await change(`take "${stale.join('", "')}" off #${issue.number}`, () => dropLabels(issue, stale));
    }

    // Looks at the request's comments instead of remembering, so requests
    // picked up before the key was added get their link too.
    async function linkOnBoard(post, issue) {
        if (!boardKey) return;
        const path = `/api/v1/posts/${post.number}/comments`;
        const comments = await boardRequest(fetch, path);
        const linked = comments.some((comment) =>
            String(comment.content).split(/[^\w:/.-]+/).some((word) => word.replace(/\.$/, '') === issue.html_url));
        if (linked) return;
        await change(`link #${issue.number} on request ${post.number}`, () => boardRequest(fetch, path, {
            method: 'POST',
            key: boardKey,
            body: { content: `You can follow the work on this on GitHub: ${issue.html_url}` },
        }));
    }

    let created = 0;
    const actions = {
        async create(post) {
            if (created >= MAX_NEW_ISSUES) {
                core.warning(`Request ${post.number}: left for the next run, ${MAX_NEW_ISSUES} issues opened already`);
                return;
            }
            created++;
            const label = STATUS_LABELS[post.status];
            const issue = await change(`open an issue for request ${post.number}, ${JSON.stringify(post.title)} (${post.status})`, async () => {
                await ensureLabel(label);
                const { data } = await rest.create({
                    owner, repo, title: issueTitle(post), body: issueBody(post), labels: ['enhancement', label.name],
                });
                await assign(post, data.number);
                return data;
            });
            if (issue) await linkOnBoard(post, issue);
        },
        async follow(post, issue) {
            await followStatus(post, issue);
            await linkOnBoard(post, issue);
        },
        async reopen(post, issue) {
            await change(`reopen #${issue.number}, request ${post.number} is ${post.status} again`, () =>
                rest.update({ owner, repo, issue_number: issue.number, state: 'open' }));
            await actions.follow(post, issue);
        },
        async complete(post, issue) {
            if (boardKey) {
                await change(`mark request ${post.number} Completed, #${issue.number} is done`, () =>
                    boardRequest(fetch, `/api/v1/posts/${post.number}/status`, {
                        method: 'PUT',
                        key: boardKey,
                        body: { status: 'completed', text: 'Coming in the next update.' },
                    }));
            } else {
                core.info(`Request ${post.number} is still ${post.status} on the board, but #${issue.number} is done`);
            }
            await actions.untrack(post, issue);
        },
        async close(post, issue) {
            const done = post.status === 'completed';
            const now = post.status === 'open' ? 'no longer planned' : `marked ${post.status}`;
            // Close before commenting: if the comment fails, the next run sees
            // a closed issue instead of commenting again.
            await change(`close #${issue.number}, request ${post.number} is ${now}`, async () => {
                await rest.update({
                    owner, repo, issue_number: issue.number, state: 'closed', state_reason: done ? 'completed' : 'not_planned',
                });
                await rest.createComment({
                    owner, repo, issue_number: issue.number, body: `Closing this because [the request](${BOARD}/posts/${post.number}) is ${now} on the board.`,
                });
            });
            await actions.untrack(post, issue);
        },
        async untrack(post, issue) {
            const names = statusLabelsOn(issue);
            if (names.length) await change(`take "${names.join('", "')}" off #${issue.number}, it's closed`, () => dropLabels(issue, names));
        },
    };

    // A board that's down for a while is not a reason to fail every half hour.
    function report(error, what) {
        if (error.temporary) core.warning(`${what}: ${error.message}. Trying again next run.`);
        else core.setFailed(`${what}: ${error.message}`);
    }

    const issues = await github.paginate(rest.listForRepo, { owner, repo, state: 'all', per_page: 100 });
    let posts;
    try {
        posts = await listRequests(fetch);
    } catch (error) {
        report(error, "Couldn't read the request board");
        return;
    }

    const tracked = issuesByRequest(issues);
    // Oldest first, so issue numbers follow the order the requests came in.
    for (const post of posts.sort((a, b) => a.number - b.number)) {
        const issue = tracked.get(post.number);
        const action = decide(post, issue);
        if (!action) continue;
        try {
            await actions[action](post, issue);
        } catch (error) {
            report(error, `Request ${post.number}`); // The others still get their turn.
        }
    }
    core.info(`Checked ${posts.length} requests against ${tracked.size} issues${boardKey ? '' : ' (no board key: the board is not updated)'}`);
}

module.exports = {
    run,
    decide,
    issueBody,
    issueTitle,
    requestNumber,
    issuesByRequest,
    BOARD,
    BOT,
    MAX_NEW_ISSUES,
    MAX_DESCRIPTION,
};
