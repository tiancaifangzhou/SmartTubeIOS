// Run with node --test scripts/test-embed-captions.mjs. Exercise the actual WKUserScript
// against a fake embed without loading a video or contacting YouTube.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { runInNewContext } from 'node:vm';
const source = readFileSync(new URL('../SmartTubeIOS/Sources/SmartTubeIOS/Views/Player/TOSCaptionScript.swift',
    import.meta.url), 'utf8').split('#"""')[1].split('"""#')[0];

function embed({ reject = false, empty = false, disabled = false, extra = [], rendered = '你好' } = {}) {
    const messages = [], requests = [], changes = [];
    const track = {languageCode: 'en', kind: 'asr', isTranslatable: true,
        baseUrl: 'https://www.youtube.com/api/timedtext?lang=en&kind=asr&sig=A%2BB&fmt=srv3'};
    let click, tick, active = {};
    const player = {
        isSubtitlesOn: () => !disabled,
        getPlayerResponse: () => ({captions: {playerCaptionsTracklistRenderer: {
            captionTracks: [track, ...extra], translationLanguages: [{languageCode: 'ja', languageName: {simpleText: '日语'}}]
        }}}),
        getOption: (_, key) => key === 'track' ? active : key === 'tracklist' ? [track] : null,
        setOption(_, key, value) {
            changes.push(value);
            if (reject || (value.translationLanguage && !active.languageCode)) return;
            active = value;
        }
    };
    const window = {__nativeYTCallback: {postMessage: raw => messages.push(JSON.parse(raw))}};
    runInNewContext(source, {window, URL, AbortSignal, location: new URL('https://www.youtube.com/embed/abc'),
        document: {getElementById: () => player, addEventListener: (_, fn) => { click = fn; },
            querySelectorAll: selector => selector === '.ytp-caption-segment' ? [{textContent: rendered}] : [],
            querySelector: () => null},
        setInterval: (fn, ms) => { if (ms === 250) tick = fn; return ms; },
        clearInterval: ms => { if (ms === 250) tick = null; }, setTimeout: fn => fn(), fetch: async url => {
            requests.push(url.href);
            return {ok: true, text: async () => empty ? '' : 'WEBVTT\n\n00:00.000 --> 00:02.000\n你好'};
        }});
    return {messages, requests, changes, select: window.__smartTubeCaptions,
        show: text => { rendered = text; tick?.(); }, tap: textContent => click({target: {textContent}})};
}
const settle = () => new Promise(resolve => setImmediate(resolve));

test('gear menu only routes language taps in auto-translate context', () => {
    const e = embed();
    e.tap('中文（简体）');
    assert.equal(e.messages.length, 0);
    e.tap('自动翻译');
    e.tap('中文（简体）');
    assert.equal(e.messages.at(-1).code, 'zh-Hans');
    e.tap('自动翻译');
    e.tap('日语');
    assert.equal(e.messages.at(-1).code, 'ja');
});

test('selects a source from Off before applying translation', async () => {
    const e = embed();
    e.select('zh-Hans', 1);
    await settle();
    assert.equal(e.changes[0].languageCode, 'en');
    assert.equal(e.changes[0].translationLanguage, undefined);
    assert.equal(e.changes[1].translationLanguage.languageCode, 'zh-Hans');
    assert.equal(e.messages.at(-1).enabled, true);
    assert.equal(e.requests.length, 0);
});

test('rejected selection falls back to signed timed text, empty results never claim success', async () => {
    for (const empty of [false, true]) {
        const e = embed({reject: true, empty});
        e.select('zh-Hant', 5);
        await settle();
        assert.ok(e.requests[0].endsWith('lang=en&kind=asr&sig=A%2BB&fmt=vtt&tlang=zh-Hant'));
        assert.equal(Boolean(e.messages.at(-1).vtt), !empty);
        assert.equal(e.messages.at(-1).enabled, undefined);
    }
});

test('rapid language switches and Off invalidate older selections', async () => {
    const e = embed();
    e.select('zh-Hans', 1);
    e.select('ja', 2);
    await settle();
    assert.deepEqual(e.messages.map(m => m.request), [2]);
    e.select('zh-Hant', 3);
    e.select('', 4);
    await settle();
    assert.equal(e.changes.at(-1).languageCode, undefined);
    assert.equal(e.messages.length, 1);
});

test('remembered track with CC still Off does not count as enabled', async () => {
    const e = embed({disabled: true});
    e.select('zh-Hans', 6);
    await settle();
    assert.equal(e.messages.at(-1).enabled, undefined);
    assert.ok(e.messages.at(-1).vtt);
});

test('auto picks an existing Chinese source before requesting simplified translation', async () => {
    for (const [codes, expected] of [[['zh-Hant'], 'zh-Hant'], [['zh-TW', 'zh-CN'], 'zh-CN'],
        [['en', 'zh'], 'zh'], [['zh-Hant', 'zh-Hans'], 'zh-Hans']]) {
        const e = embed({extra: codes.map(languageCode => ({languageCode}))});
        e.select('zh-Hans', 7, true);
        await settle();
        assert.equal(e.messages.at(-1).code, expected);
        assert.equal(e.messages.at(-1).enabled, true);
        assert.equal(Boolean(e.changes.at(-1).translationLanguage), codes.length === 0);
    }
});


test('a selected Chinese preference without actual Chinese text still triggers caption retrieval', async () => {
    for (const rendered of ['', 'Only the source is showing']) {
        const e = embed({rendered});
        e.select('zh-Hans', 5);
        await settle();
        assert.ok(e.messages.at(-1).vtt);
        assert.equal(e.messages.at(-1).enabled, undefined);
        assert.equal(e.changes.at(-1).translationLanguage, undefined);
    }
});

test('automatic translation retains original and streams changes even when YouTube translation is empty', async () => {
    const e = embed({empty: true, rendered: ''});
    e.select('zh-Hans', 12, true);
    await settle();
    assert.equal(e.messages[0].sourceOnly, true);
    assert.ok(e.changes.every(t => !t.translationLanguage));
    assert.equal(e.requests.length, 1);
    e.show('first line');
    e.show('first line');
    e.show('second line');
    e.show('');
    assert.deepEqual(e.messages.slice(1).map(m => m.line), ['first line','second line','']);
    assert.equal(e.messages[1].source, 'en');
    e.select('', 13);
    e.show('after off');
    assert.equal(e.messages.length, 4);
});

test('separately downloaded Chinese text can supersede the live source', async () => {
    const e = embed();
    e.select('zh-Hans', 8, true);
    await settle();
    assert.equal(e.messages[0].sourceOnly, true);
    assert.match(e.messages.at(-1).vtt, /你好/);
});
