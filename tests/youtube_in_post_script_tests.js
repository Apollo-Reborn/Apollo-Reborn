#!/usr/bin/env node
// Runs the page script of a YouTube video playing in its post, extracted from
// ApolloYouTubeInPost.xm, against stand-in <video>s and records what it posts to
// the native side. The point of it: only the video the app acts on may speak, so a
// second <video> in YouTube's page can't pause, mute or resize ours.
const fs = require('fs');
const vm = require('vm');

const source = fs.readFileSync(process.env.SOURCE || `${__dirname}/../src/ApolloYouTubeInPost.xm`, 'utf8');
const mainVideo = (source.match(/#define YTPOST_MAIN_VIDEO "((?:\\.|[^"\\])*)"/) || [])[1];
const start = source.indexOf('static NSString *const kYTPostFrameScript = @""');
const end = source.indexOf('"})();";', start);
if (start < 0 || end < 0) throw new Error('could not extract kYTPostFrameScript');
const parts = [];
for (const line of source.slice(start, end + '"})();"'.length).split('\n')) {
    const match = line.replace('" YTPOST_MAIN_VIDEO "', mainVideo).match(/^\s*"((?:\\.|[^"\\])*)"/);
    if (match) parts.push(JSON.parse(`"${match[1]}"`));
}
const script = parts.join('');

let checks = 0;
let failures = 0;
function check(actual, expected, name) {
    checks++;
    if (JSON.stringify(actual) === JSON.stringify(expected)) return;
    failures++;
    console.error(`FAIL: ${name}\n  got      ${JSON.stringify(actual)}\n  expected ${JSON.stringify(expected)}`);
}

// WebKit's HTMLVideoElement, as far as the script reads it.
class Video {
    constructor({ main = false, paused = true, muted = false, width = 1280, height = 720 } = {}) {
        Object.assign(this, { main, paused, ended: false, currentTime: 0, duration: 100, videoWidth: width, videoHeight: height });
        this._muted = muted; this.volume = 1; this.webkitPresentationMode = 'inline'; this.listeners = {};
    }
    addEventListener(type, fn) { (this.listeners[type] = this.listeners[type] || []).push(fn); }
    fire(type) { for (const fn of this.listeners[type] || []) fn({ type }); }
    get muted() { return this._muted; }
    set muted(value) { this._muted = value; this.fire('volumechange'); }
    play() { this.paused = false; this.fire('playing'); }
    pause() { this.paused = true; this.fire('pause'); }
    finish() { this.ended = true; this.pause(); }
    resize(w, h) { this.videoWidth = w; this.videoHeight = h; this.fire('resize'); }
    setMode(mode) { this.webkitPresentationMode = mode; this.fire('webkitpresentationmodechanged'); }
}

function page(videos, hostname = 'www.youtube.com') {
    const posted = [];
    let mutated = () => {};
    const context = {
        Date, isFinite, location: { hostname },
        window: { webkit: { messageHandlers: { apolloYouTubeInPost: { postMessage: (m) => posted.push([m.k, m.v]) } } } },
        document: {
            createElement: () => ({}), head: { appendChild() {} },
            getElementsByTagName: () => videos,
            querySelector: (q) => (q === 'video' ? videos[0] : q === 'video.html5-main-video' ? videos.find((v) => v.main) : null) || null,
        },
        MutationObserver: class { constructor(fn) { mutated = fn; } observe() {} },
    };
    vm.runInNewContext(script, context);
    return {
        // What it said since the last call. 'time' is left out unless asked for.
        said(withTime) { return posted.splice(0).filter((r) => withTime || r[0] !== 'time').map((r) => r.join(':')); },
        change(next) { videos.splice(0, videos.length, ...next); mutated(); },
    };
}

// One video: starts, sound, pause, end.
{
    const v = new Video();
    const p = page([v]);
    check(p.said(), ['size:1280,720', 'frame:1'], 'a paused video is only introduced');
    v.play();
    check(p.said(), ['size:1280,720', 'muted:0', 'play:1'], 'playing');
    v.muted = true; v.muted = false; v.volume = 0; v.fire('volumechange');
    check(p.said(), ['muted:1', 'muted:0', 'muted:1'], 'sound follows mute and volume 0');
    v.setMode('fullscreen');
    check(p.said(), ['mode:fullscreen'], 'mode');
    v.pause();
    check(p.said(), ['play:0'], 'a pause is reported');
    v.finish();
    check(p.said(), [], 'the end is not a pause (YouTube reports it)');
    v.fire('seeked');
    check(p.said(true), ['time:0,100'], 'a seek reports the time');
}

// Already playing, and muted, when the script arrives.
check(page([new Video({ paused: false, muted: true })]).said(), ['size:1280,720', 'frame:1', 'muted:1', 'play:1'], 'wiring a muted playing video');

// A second video in the page: nothing it does is ours.
for (const [name, order] of [['after ours', (a, b) => [a, b]], ['before ours', (a, b) => [b, a]]]) {
    const ours = new Video({ main: true }), other = new Video({ width: 320, height: 320 });
    const p = page([ours]);
    ours.play(); p.said();
    p.change(order(ours, other));
    check(p.said(), [], `a second video ${name}: not introduced`);
    other.play(); other.muted = true; other.resize(300, 400); other.setMode('fullscreen'); other.fire('waiting'); other.fire('seeked'); other.pause();
    check(p.said(true), [], `a second video ${name}: plays, mutes, resizes and stops unheard`);
    ours.pause();
    check(p.said(), ['play:0'], `a second video ${name}: ours is still heard`);
}

// Without YouTube's class the first one is ours, the one the app acts on.
{
    const first = new Video(), second = new Video();
    const p = page([first, second]); p.said();
    second.play(); second.pause();
    check(p.said(true), [], 'no class: the second one is unheard');
    first.play();
    check(p.said().includes('play:1'), true, 'no class: the first one is heard');
}

// YouTube swaps its video: the removed one stops, the new one starts.
{
    const old = new Video({ main: true }), next = new Video({ main: true, width: 720, height: 1280 });
    const p = page([old]);
    old.play(); p.said();
    p.change([next]);
    old.pause(); // WebKit pauses a removed video
    check(p.said(), ['size:720,1280', 'frame:1', 'wait:1'], 'swapped: the new one is introduced as loading, the old one\'s pause is not ours');
    next.play();
    check(p.said(), ['size:720,1280', 'muted:0', 'play:1'], 'swapped: the new one plays');
    old.muted = true; old.play();
    check(p.said(true), [], 'swapped: the old one stays unheard');
}

// Not YouTube's frame: nothing at all.
for (const host of ['example.com', 'youtube.com.example.com', 'notyoutube.com']) {
    const v = new Video(); const p = page([v], host); v.play();
    check(p.said(true), [], `${host} is left alone`);
}

console.log(failures ? `youtube in-post script tests: ${failures} of ${checks} FAILED` : `youtube in-post script tests: ${checks} checks passed`);
process.exit(failures ? 1 : 0);
