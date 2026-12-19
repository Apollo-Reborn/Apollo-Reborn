#!/usr/bin/env node
// Runs the YouTube PiP page script extracted from ApolloYouTubePiP.xm against
// a stand-in <video> and records what it posts to the native side. Covers the
// sound reports: a muted video entering PiP, unmuting and muting again
// without leaving PiP, volume 0, and the owner key every report carries.
const fs = require('fs');
const vm = require('vm');

const source = fs.readFileSync(`${__dirname}/../src/ApolloYouTubePiP.xm`, 'utf8');
const start = source.indexOf('static NSString *const kYTPiPScript = @""');
const end = source.indexOf('"})();";', start);
if (start < 0 || end < 0) throw new Error('could not extract kYTPiPScript');
const parts = [];
for (const line of source.slice(start, end + '"})();"'.length).split('\n')) {
    const match = line.match(/^\s*"((?:\\.|[^"\\])*)"/);
    if (match) parts.push(JSON.parse(`"${match[1]}"`));
}
const script = parts.join('');

let checks = 0;
let failures = 0;
function check(ok, name) {
    checks++;
    if (!ok) { failures++; console.error(`FAIL: ${name}`); }
}

// WebKit's HTMLVideoElement, as far as the script reads it.
class Video {
    constructor({ paused = true, muted = false, volume = 1 } = {}) {
        this.paused = paused; this._muted = muted; this._volume = volume;
        this.webkitPresentationMode = 'inline'; this.isConnected = true; this.listeners = {};
    }
    addEventListener(type, fn) { (this.listeners[type] = this.listeners[type] || []).push(fn); }
    fire(type) { for (const fn of this.listeners[type] || []) fn({ type }); }
    get muted() { return this._muted; }
    set muted(value) { if (this._muted !== value) { this._muted = value; this.fire('volumechange'); } }
    get volume() { return this._volume; }
    set volume(value) { if (this._volume !== value) { this._volume = value; this.fire('volumechange'); } }
    play() { this.paused = false; this.fire('playing'); }
    pause() { this.paused = true; this.fire('pause'); }
    setMode(mode) { this.webkitPresentationMode = mode; this.fire('webkitpresentationmodechanged'); }
}

function page(video) {
    const posted = [];
    const context = {
        Math,
        window: { webkit: { messageHandlers: { apolloYouTubePiP: { postMessage: (m) => posted.push(m) } } }, addEventListener() {} },
        document: {
            getElementsByTagName: (tag) => (tag === 'video' ? [video] : []),
        },
        MutationObserver: class { observe() {} },
    };
    context.window.window = context.window;
    vm.runInNewContext(script, context);
    // Strip the '@<frame>.<n>' key, but keep it to check it is there.
    const bodies = () => posted.map((m) => m.slice(0, m.lastIndexOf('@')));
    return { posted, bodies, take() { const b = bodies(); posted.length = 0; return b; } };
}

// A muted video that is already playing as the script wires it.
{
    const v = new Video({ paused: false, muted: true });
    const p = page(v);
    check(p.posted.every((m) => /@[a-z0-9]+\.(\d+|doc)$/.test(m)), 'every report carries the video key');
    const wired = p.take();
    check(JSON.stringify(wired) === JSON.stringify(['doc', 'snd:0', 'play:1']), `wiring a muted playing video: ${wired}`);

    v.setMode('picture-in-picture');
    const entry = p.take();
    check(JSON.stringify(entry) === JSON.stringify(['mode:picture-in-picture', 'snd:0', 'play:1']),
          `muted entry into PiP reports snd:0 before play:1: ${entry}`);

    v.muted = false;
    check(JSON.stringify(p.take()) === JSON.stringify(['snd:1']), 'unmuting in PiP reports snd:1');
    v.muted = true;
    check(JSON.stringify(p.take()) === JSON.stringify(['snd:0']), 'muting again in PiP reports snd:0');
    v.muted = false;
    v.volume = 0;
    check(JSON.stringify(p.take()) === JSON.stringify(['snd:1', 'snd:0']), 'volume 0 reports snd:0');
    v.volume = 0.5;
    check(JSON.stringify(p.take()) === JSON.stringify(['snd:1']), 'volume back up reports snd:1');
    check(v.webkitPresentationMode === 'picture-in-picture', 'all of it without leaving PiP');

    v.pause();
    check(JSON.stringify(p.take()) === JSON.stringify(['play:0']), 'pause reports play:0 only');
    v.play();
    check(JSON.stringify(p.take()) === JSON.stringify(['snd:1', 'play:1']), 'resuming reports the sound first');
    v.setMode('inline');
    check(JSON.stringify(p.take()) === JSON.stringify(['mode:inline', 'snd:1', 'play:1']), 'leaving PiP reports all three');
}

// An unmuted paused video: sound state on wiring, no play report.
{
    const v = new Video({ paused: true, muted: false });
    const p = page(v);
    check(JSON.stringify(p.take()) === JSON.stringify(['doc', 'snd:1']), 'wiring an unmuted paused video');
}

if (failures) {
    console.error(`youtube_pip_script_tests: ${failures} of ${checks} check(s) failed`);
    process.exit(1);
}
console.log(`youtube_pip_script_tests: all ${checks} checks passed`);
