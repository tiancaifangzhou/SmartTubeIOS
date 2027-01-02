// Run with node scripts/test-embed-captions.mjs. Exercise the actual WKUserScript
// against a fake embed without loading a video or contacting YouTube.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { runInNewContext } from 'node:vm';
const source = readFileSync(new URL('../SmartTubeIOS/Sources/SmartTubeIOS/Views/Player/TOSCaptionScript.swift',
    import.meta.url), 'utf8').split('#"""')[1].split('"""#')[0];

function embed({ reject = false, empty = false, disabled = false, extra = [], rendered = '你好',
    initial = {}, resources = [], respond, onDelay, onWait, currentTime = 2588, raw = true, list = true, captionNode, textTracks = [] } = {}) {
    const messages = [], requests = [], changes = [];
    const track = {languageCode: 'en', kind: 'asr', isTranslatable: true,
        baseUrl: 'https://www.youtube.com/api/timedtext?lang=en&kind=asr&sig=A%2BB&fmt=srv3'};
    let click, tick, active = initial;
    const video = {textTracks, currentTime, paused: false, readyState: 4};
    const player = {
        isSubtitlesOn: () => !disabled,
        getPlayerResponse: () => ({captions: {playerCaptionsTracklistRenderer: {
            captionTracks: raw ? [track, ...extra] : [], translationLanguages: [{languageCode: 'ja', languageName: {simpleText: '日语'}}]
        }}}),
        getOption: (_, key) => key === 'track' ? active : key === 'tracklist' && list ? [track] : null,
        setOption(_, key, value) {
            changes.push(value);
            if (reject || (value.translationLanguage && !active.languageCode)) return;
            active = value;
        }
    };
    const window = {__nativeYTCallback: {postMessage: raw => messages.push(JSON.parse(raw))}};
    if (captionNode) Object.assign(window, {innerWidth: 1024, innerHeight: 768,
        getComputedStyle: node => node.style});
    runInNewContext(source, {window, URL, AbortSignal, AbortController, location: new URL('https://www.youtube.com/embed/abc'),
        document: {getElementById: () => player, addEventListener: (_, fn) => { click = fn; },
            querySelectorAll: selector => selector === '.ytp-caption-segment' ? [{...captionNode, textContent: rendered}] : [],
            querySelector: s => s === 'video' ? video : null},
        performance: {getEntriesByType: () => resources.map(name => ({name}))},
        setInterval: (fn, ms) => { if (ms === 250) tick = fn; return ms; },
        clearInterval: ms => { if (ms === 250) tick = null; }, setTimeout: (fn, ms) => {
            onDelay?.(ms);
            // Drain the microtasks of a fast response before the player starts.
            if (ms === 120) return setImmediate(fn);
            // Count the cue poll only. A concurrent network retry has its own timer.
            if (ms === 250) rendered = onWait?.({ms, active, video}) ?? rendered;
            fn();
        }, fetch: async (url, options) => {
            requests.push(url.href);
            if (respond) return respond(url, options);
            return {ok: true, text: async () => empty ? '' : 'WEBVTT\n\n00:00.000 --> 00:02.000\n你好'};
        }});
    return {messages, requests, changes, select: window.__smartTubeCaptions,
        device: window.__smartTubeLive, original: window.__smartTubeOriginal,
        show: text => { rendered = text; tick?.(); }, tap: textContent => click({target: {textContent}})};
}
const settle = () => new Promise(resolve => setImmediate(() => setImmediate(resolve)));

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

test('non-Chinese languages still use the player translator from Off', async () => {
    const e = embed({rendered: 'こんにちは'});
    e.select('ja', 1);
    await settle();
    assert.equal(e.changes[0].languageCode, 'en');
    assert.equal(e.changes[0].translationLanguage, undefined);
    assert.equal(e.changes[1].translationLanguage.languageCode, 'ja');
    assert.equal(e.messages.at(-1).enabled, true);
    assert.equal(e.requests.length, 0);
});

test('manual simplified Chinese from Off starts the source and loads translated cues separately', async () => {
    const e = embed({rendered: ''});
    e.select('zh-Hans', 1);
    await settle();
    assert.deepEqual(e.changes.map(t => t.languageCode), ['en']);
    assert.ok(e.changes.every(t => !t.translationLanguage));
    assert.equal(e.messages[0].sourceOnly, true);
    assert.match(e.messages.at(-1).vtt, /你好/);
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


test('automatic Chinese prefers manual tracks across scripts and replaces active ASR of the same language', async () => {
    const simplified = {languageCode: 'zh-Hans', vssId: '.zh-Hans'};
    const traditional = {languageCode: 'zh-Hant', vssId: '.zh-Hant'};
    const generatedTraditional = {languageCode: 'zh-Hant', kind: 'asr'};
    for (const marker of [{kind: 'asr'}, {vssId: 'a.zh-Hans'}]) {
        const generated = {languageCode: 'zh-Hans', ...marker};
        for (const [extra, expected] of [
            [[generated, traditional], traditional],
            [[traditional, generated], traditional],
            [[generated, traditional, simplified], simplified],
            [[generatedTraditional, generated], generated],
            [[generatedTraditional], generatedTraditional]
        ]) {
            const e = embed({extra, initial: expected === simplified ? generated : {}});
            e.select('zh-Hans', 46, true);
            await settle();
            assert.deepEqual({...e.changes.at(-1)}, expected);
            assert.equal(e.messages.at(-1).enabled, true);
            assert.equal(e.requests.length, 0);
        }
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
    assert.ok(e.changes.some(t => t.translationLanguage?.languageCode === 'zh-Hans'));
    assert.equal(e.changes.at(-1).languageCode, 'en');
    assert.equal(e.changes.at(-1).translationLanguage, undefined);
    assert.equal(e.messages[1].cloudFailed, true);
    assert.deepEqual(e.requests.map(url => new URL(url).searchParams.get('fmt')), ['vtt','vtt','json3']);
    e.show('first line');
    e.show('first line');
    e.show('second line');
    e.show('');
    assert.deepEqual(e.messages.slice(2).map(m => m.line), ['first line','second line','']);
    assert.equal(e.messages[2].source, 'en');
    e.select('', 13);
    e.show('after off');
    assert.equal(e.messages.length, 5);
});

test('separately downloaded Chinese text can supersede the live source', async () => {
    const e = embed();
    e.select('zh-Hans', 8, true);
    await settle();
    assert.equal(e.messages[0].sourceOnly, true);
    assert.match(e.messages.at(-1).vtt, /你好/);
});

test('manual cloud selection restores the original when both translation methods return no Chinese', async () => {
    const e = embed({empty: true, rendered: 'source', initial: {languageCode:'en'}});
    e.select('zh-Hans', 20);
    await settle();
    assert.equal(e.changes[0].translationLanguage.languageCode, 'zh-Hans');
    assert.equal(e.changes.at(-1).languageCode, 'en');
    assert.equal(e.changes.at(-1).translationLanguage, undefined);
    assert.ok(e.messages.every(m => !m.enabled));
    assert.ok(e.messages.some(m => m.sourceOnly));
    e.show('still here');
    assert.equal(e.messages.at(-1).line, 'still here');
});

test('gear already reports Chinese but there are no translated cues', async () => {
    const e = embed({empty: true, rendered: '', initial: {
        languageCode: 'en', translationLanguage: {languageCode:'zh-Hans'}}});
    e.select('zh-Hans', 21);
    await settle();
    assert.equal(e.changes.at(-1)?.languageCode, 'en');
    assert.equal(e.changes.at(-1)?.translationLanguage, undefined);
    assert.equal(e.messages[0].sourceOnly, true);
});

test('a working Chinese translation selected from the gear is left alone', async () => {
    const e = embed({initial: {languageCode:'en', translationLanguage:{languageCode:'zh-Hans'}}});
    e.select('zh-Hans', 22);
    await settle();
    assert.deepEqual(e.changes, []);
    assert.equal(e.messages.at(-1).enabled, true);
});

test('player session caption URL recovers empty metadata response at 43:08, ignoring unrelated requests', async () => {
    const good = 'https://www.youtube.com/api/timedtext?v=abc&lang=en&kind=asr&sig=B%2BC&fmt=json3';
    const resources = [good, good.replace('abc', 'other'), good.replace('en&', 'fr&'),
        good.replace('www.youtube.com', 'invalid.example'), good.replace('asr', 'other')];
    const e = embed({rendered: 'source', resources, respond: url => ({ok: true,
        text: async () => url.searchParams.get('v') === 'abc' ? 'WEBVTT\n\n00:43:08.000 --> 00:43:10.000\n测试' : ''})});
    e.select('zh-Hans', 23, true);
    await settle();
    assert.ok(e.requests.includes(good.replace('fmt=json3', 'fmt=vtt&tlang=zh-Hans')));
    assert.ok(e.requests.every(u => u.includes('sig=A%2BB') || u === good.replace('fmt=json3', 'fmt=vtt&tlang=zh-Hans')));
    assert.match(e.messages.at(-1).vtt, /00:43:08.000.*\n测试/);
});

test('tracklist works without raw player metadata', async () => {
    const e = embed({raw: false, rendered: 'source'});
    e.select('zh-Hans', 24, true);
    await settle();
    assert.match(e.messages.at(-1).vtt, /你好/);
});

test('WebKit hidden active caption cues can feed device translation', async () => {
    const e = embed({rendered: '', empty: true, textTracks: [
        {kind:'metadata',mode:'hidden',activeCues:[{text:'ignore'}]},
        {kind:'subtitles',mode:'hidden',activeCues:[{text:'active subtitle'}]}
    ]});
    e.select('zh-Hans', 25, true);
    await settle();
    e.show('');
    assert.equal(e.messages.at(-1).line, 'active subtitle');
});

test('turning Off during a pending network response prevents a stale overlay', async () => {
    let finish;
    const e = embed({rendered:'source', respond: () => new Promise(resolve => { finish = resolve; })});
    e.select('zh-Hans', 26, true);
    await settle();
    e.select('', 27);
    finish({ok: true, text: async () => 'WEBVTT\n\n00:43:08.000 --> 00:43:10.000\n迟到的字幕'});
    await settle();
    assert.deepEqual(e.messages.map(m => m.sourceOnly), [true]);
    assert.equal(e.changes.at(-1).languageCode, undefined);
});

test('a later source request can recover from a network error without resetting CC', async () => {
    const resources = [];
    const e = embed({resources, respond: url => {
        if (!url.searchParams.has('v')) {
            resources.push('https://www.youtube.com/api/timedtext?v=abc&lang=en&kind=asr&fmt=srv3');
            throw new Error('unavailable');
        }
        return {ok:true, text: async () => 'WEBVTT\n\n00:43:08.000 --> 00:43:10.000\n已恢复'};
    }});
    e.select('zh-Hans', 28, true);
    await settle();
    assert.equal(e.requests.length, 2);
    assert.match(e.messages.at(-1).vtt, /已恢复/);
    assert.deepEqual(e.changes.map(t => t.languageCode), ['en']);
});

test('an embed without track metadata can use its current video caption request', async () => {
    const resources = ['https://www.youtube.com/api/timedtext?v=abc&lang=en&kind=asr&fmt=json3',
        'https://www.youtube.com/api/timedtext?v=other&lang=fr&fmt=json3'];
    const e = embed({raw: false, list: false, resources, rendered: 'source'});
    e.select('zh-Hans', 29, true);
    await settle();
    assert.equal(e.messages[0].sourceOnly, true);
    assert.equal(e.requests.length, 1);
    assert.match(e.requests[0], /v=abc&lang=en&kind=asr&fmt=vtt&tlang=zh-Hans/);
    assert.match(e.messages.at(-1).vtt, /你好/);
});

test('a stale Chinese preference cannot make an English source skip translation', async () => {
    const e = embed({initial: {languageCode: 'zh-Hans'}, reject: true, rendered: '', empty: true});
    e.select('zh-Hans', 30, true);
    await settle();
    e.show('source');
    assert.equal(e.messages.at(-1).source, 'en');
});

test('an empty caption list never borrows another video or an external track', async () => {
    const resources = ['https://www.youtube.com/api/timedtext?v=other&lang=en',
        'https://example.com/api/timedtext?v=abc&lang=en'];
    const e = embed({raw: false, list: false, resources, rendered: ''});
    e.select('zh-Hans', 31, true);
    await settle();
    assert.equal(e.requests.length, 0);
    assert.equal(e.messages.at(-1).enabled, undefined);
});

test('original Chinese from the current video is loaded directly without translation when metadata is absent', async () => {
    const resources = ['https://www.youtube.com/api/timedtext?v=abc&lang=zh-Hant&fmt=json3'];
    const e = embed({raw: false, list: false, resources, rendered: '', reject: true});
    e.select('zh-Hans', 32, true);
    await settle();
    assert.deepEqual(e.requests, ['https://www.youtube.com/api/timedtext?v=abc&lang=zh-Hant&fmt=vtt']);
    assert.equal(e.messages.at(-1).code, 'zh-Hant');
    assert.match(e.messages.at(-1).vtt, /你好/);
});

test('original mode exits live translation and strips the translated track', async () => {
    const e = embed({initial: {languageCode:'en', translationLanguage:{languageCode:'zh-Hans'}}});
    e.original(33);
    assert.equal(e.changes.at(-1).languageCode, 'en');
    assert.equal(e.changes.at(-1).translationLanguage, undefined);
    e.device(34);
    e.show('hello');
    e.original(35);
    e.show('next');
    await settle();
    assert.deepEqual(e.messages.map(m => m.request), [34]);
    assert.equal(e.requests.length, 0);
});

test('device to automatic to off invalidates both timers and pending Chinese text', async () => {
    let finish;
    const e = embed({rendered:'source', respond: () => new Promise(resolve => { finish = resolve; })});
    e.device(36);
    e.show('device');
    e.select('zh-Hans', 37, true);
    await settle();
    e.show('waiting for Chinese');
    e.select('', 38);
    e.show('after off');
    finish({ok: true, text: async () => 'WEBVTT\n\n00:43:08.000 --> 00:43:10.000\n迟到的译文'});
    await settle();
    assert.deepEqual(e.messages.map(m => m.request), [36,37,37]);
    assert.ok(e.messages[1].sourceOnly);
    assert.equal(e.changes.at(-1).languageCode, undefined);
});

test('device to another language stops sending the original stream', async () => {
    const e = embed();
    e.device(39);
    e.show('device');
    e.select('ja', 40);
    await settle();
    e.show('日本語');
    assert.deepEqual(e.messages.map(m => m.request), [39,40]);
    assert.equal(e.messages.at(-1).enabled, true);
    assert.equal(e.messages.at(-1).code, 'ja');
});

test('explicit cloud selection can use the YouTube translator after device mode, and switch back', async () => {
    const e = embed({empty:true,rendered:'English'});
    e.device(41);
    e.show('English');
    e.select('zh-Hans', 42);
    await Promise.resolve();
    e.show('云端译文');
    await settle();
    assert.equal(e.changes.at(-1).translationLanguage.languageCode, 'zh-Hans');
    assert.equal(e.messages.at(-1).request, 42);
    assert.equal(e.messages.at(-1).enabled, true);
    e.device(43);
    e.show('next line');
    assert.equal(e.changes.at(-1).translationLanguage, undefined);
    assert.equal(e.messages.at(-1).request, 43);
    assert.equal(e.messages.at(-1).source, 'en');
});

test('late cloud result cannot override device selection or a native overlay', async () => {
    for (const device of [true, false]) {
        let finish;
        const e = embed({rendered:'source', respond: () => new Promise(resolve => { finish = resolve; })});
        e.select('zh-Hans', 44);
        await settle();
        if (device) e.device(45);
        else e.select('', 44);
        finish({ok: true, text: async () => 'WEBVTT\n\n00:43:08.000 --> 00:43:10.000\n旧字幕'});
        await settle();
        assert.deepEqual(e.messages.map(m => m.sourceOnly), [true]);
        e.show('new source');
        assert.equal(e.messages.at(-1).request, device ? 45 : 44);
    }
});

test('the player can win before a stalled file in automatic, manual and retry modes', async () => {
    for (const [automatic, retry] of [[true,false], [false,false], [false,true]]) {
        let finish, signal, elapsed = 0;
        const e = embed({list:false, rendered:'English',
            onDelay: ms => { elapsed += ms; },
            respond: (_, options) => {
                signal = options.signal;
                return new Promise(resolve => { finish = resolve; });
            },
            onWait: ({active}) => active.translationLanguage ? '播放器先返回中文' : 'English'});
        e.select('zh-Hans', 90, automatic, retry);
        await settle();
        assert.equal(e.messages.at(-1).enabled, true);
        assert.ok(elapsed <= 400, 'no tracklist, retry or network timeout delay with metadata ready');
        assert.equal(signal.aborted, true);
        finish({ok:true, text:async () => vttAtResume});
        await settle();
        assert.equal(e.requests.length, 1);
        assert.deepEqual(e.messages.map(m => m.enabled), [undefined, true]);
    }
});

test('a slow file can still win while the player waits for its first translated line', async () => {
    let finish, polls = 0;
    const e = embed({rendered:'source', respond: () => new Promise(resolve => { finish = resolve; }),
        onWait: ({active}) => {
            if (active.translationLanguage && ++polls === 1) finish({ok:true, text:async () => vttAtResume});
        }});
    e.select('zh-Hans', 91, true);
    await settle();
    assert.ok(polls > 0 && polls < 10);
    assert.equal(e.requests.length, 1);
    assert.match(e.messages.at(-1).vtt || '', /恢复后的中文/);
    assert.equal(e.changes.at(-1).translationLanguage, undefined);
    assert.ok(!e.messages.some(m => m.cloudFailed || m.enabled));
});

test('a slow download is cancelled when the user switches to original subtitles', async () => {
    let signal, finish;
    const e = embed({rendered:'source', respond: (_, options) => {
        signal = options.signal;
        return new Promise(resolve => { finish = resolve; });
    }});
    e.select('zh-Hans', 92, true);
    await settle();
    assert.equal(signal.aborted, false);
    assert.equal(e.requests.length, 1);
    e.original(93);
    assert.equal(signal.aborted, true);
    finish({ok:true, text:async () => vttAtResume});
    await settle();
    assert.deepEqual(e.messages.map(m => m.sourceOnly), [true]);
    assert.equal(e.changes.at(-1).translationLanguage, undefined);
});

test('automatic cloud selection waits for a Chinese cue arriving 4.5s after track activation', async () => {
    let cloudMs = 0;
    const e = embed({empty: true, rendered: 'source', onWait: ({active, ms}) => {
        if (active.translationLanguage) cloudMs += ms;
        if (cloudMs >= 4500) return '延迟到达的字幕';
    }});
    e.select('zh-Hans', 47, true);
    await settle();
    assert.equal(e.messages.at(-1).enabled, true, JSON.stringify({cloudMs, messages:e.messages}));
    assert.ok(!e.messages.some(m => m.cloudFailed));
});

test('automatic mode retries a temporary empty response even if the timed-text URL is unchanged', async () => {
    let calls = 0;
    const e = embed({rendered: 'source', respond: () => ({ok: true,
        text: async () => ++calls === 1 ? '' : 'WEBVTT\n\n00:43:08.000 --> 00:43:10.000\n云端成功'})});
    e.select('zh-Hans', 48, true);
    await settle();
    assert.match(e.messages.at(-1).vtt ?? '', /云端成功/);
    assert.equal(calls, 2);
    assert.ok(!e.messages.some(m => m.cloudFailed));
});

test('startup buffering does not consume the cue budget and accepted tracks are not restarted', async () => {
    let cloudMs = 0;
    const e = embed({empty:true, rendered:'', onWait: ({ms, active, video}) => {
        if (!active.translationLanguage) return;
        cloudMs += ms;
        video.readyState = cloudMs <= 3500 ? 2 : 4;
        return cloudMs >= 10000 ? '缓冲后的第一句' : '';
    }});
    e.select('zh-Hans', 49, true);
    await settle();
    assert.equal(e.messages.at(-1).enabled, true);
    assert.equal(e.changes.filter(t => t.translationLanguage).length, 1);
});

test('a player that stays paused eventually reports failure exactly once', async () => {
    let cloudMs = 0;
    const e = embed({empty:true, rendered:'', onWait: ({ms, active, video}) => {
        if (active.translationLanguage) cloudMs += ms;
        video.paused = true;
    }});
    e.select('zh-Hans', 50, true);
    await settle();
    assert.equal(cloudMs, 12000);
    assert.equal(e.messages.filter(m => m.cloudFailed).length, 1);
    assert.equal(e.changes.at(-1).languageCode, 'en');
    assert.equal(e.changes.at(-1).translationLanguage, undefined);
});

test('pending cloud retry cannot fail early or override a manual choice', async () => {
    for (const action of ['wait', 'off', 'device']) {
        let finish, calls = 0;
        const e = embed({rendered:'source', respond: () => {
            if (++calls === 1) return {ok:true, text:async () => ''};
            return new Promise(resolve => { finish = resolve; });
        }});
        e.select('zh-Hans', 51, true);
        await settle();
        assert.deepEqual(e.messages.map(m => m.sourceOnly), [true]);
        if (action === 'off') e.select('', 52);
        if (action === 'device') e.device(52);
        finish({ok:true, text:async () => 'WEBVTT\n\n00:43:08.000 --> 00:43:10.000\n延迟译文'});
        await settle();
        assert.ok(!e.messages.some(m => m.cloudFailed));
        assert.equal(e.messages.filter(m => m.vtt).length, action === 'wait' ? 1 : 0);
        if (action === 'off') assert.equal(e.changes.at(-1).languageCode, undefined);
        if (action === 'device') {
            e.show('new source');
            assert.equal(e.messages.at(-1).request,52);
        }
    }
});

test('translated overlays measure the visible YouTube text, including CSS transforms', async () => {
    const captionNode = {style:{fontSize:'24px'}, offsetHeight:32,
        getBoundingClientRect:()=>({width:300,height:40,top:600})};
    const e = embed({captionNode, rendered:'source'});
    e.select('zh-Hans', 60, true);
    await settle();
    const styles = () => e.messages.filter(m=>m.type === 'captionStyle');
    assert.deepEqual(styles(), [{type:'captionStyle',request:60,size:30,width:1024,height:768,top:600}]);
    assert.ok(e.messages.at(-1).vtt);
    e.device(61);
    e.show('source');
    e.show('next');
    assert.equal(styles().length, 2);
    captionNode.style.fontSize='32px';
    e.show('next');
    assert.equal(styles().at(-1).size, 40);
    assert.equal(styles().at(-1).request, 61);
    captionNode.style.visibility='hidden';
    captionNode.style.fontSize='12px';
    e.show('hidden');
    assert.equal(styles().length, 3);
});

const vttAtResume = 'WEBVTT\n\n00:43:08.000 --> 00:43:10.000\n恢复后的中文';
const jsonAtResume = JSON.stringify({events:[
    {tStartMs:2588000,dDurationMs:2000,segs:[{utf8:'恢复后的'},{utf8:'中文'}]},
    {tStartMs:2590000,dDurationMs:500,segs:[{utf8:'\n'}]}
]});
test('manual cloud uses the current translated player resource, ignoring other videos, domains and destinations', async () => {
    const current='https://www.youtube.com/api/timedtext?v=abc&lang=en&kind=asr&sig=K%2B9&fmt=json3&tlang=zh-Hans';
    const resources=[current,current.replace('abc','else'),current.replace('www.youtube.com','example.com'),
        current.replace('Hans','Hant'),current.replace('lang=en','lang=fr')];
    const e=embed({resources, rendered:'source',respond:url=>({ok:true,
        text:async()=>url.href===current ? jsonAtResume : ''})});
    e.select('zh-Hans',61);
    await settle();
    assert.match(e.messages.at(-1).vtt || '',/00:43:08.000 --> 00:43:10.000\n恢复后的中文/);
    assert.deepEqual(e.requests,[current]);
});

test('cloud retries in JSON3 when the VTT response is empty without altering signed parameters', async () => {
    const e=embed({rendered:'source',respond:url=>({ok:true,
        text:async()=>url.searchParams.get('fmt')==='json3'?jsonAtResume:''})});
    e.select('zh-Hans',62);
    await settle();
    assert.match(e.messages.at(-1).vtt || '',/恢复后的中文/);
    assert.ok(e.requests.every(u=>u.includes('sig=A%2BB') && u.includes('tlang=zh-Hans')));
});

test('an alternate translatable source is used if the preferred source has no translation', async () => {
    const alt={languageCode:'fr',isTranslatable:true,baseUrl:'https://www.youtube.com/api/timedtext?v=abc&lang=fr'};
    const e=embed({rendered:'source',initial:{languageCode:'en'},extra:[alt],
        respond:url=>({ok:true,text:async()=>url.searchParams.get('lang')==='fr'?vttAtResume:''})});
    e.select('zh-Hans',63);
    await settle();
    assert.match(e.messages.at(-1).vtt || '',/恢复后的中文/);
    assert.ok(e.requests.some(u=>u.includes('lang=fr') && u.includes('tlang=zh-Hans')));
});

test('a silent opening does not lose a translated cue after 14 seconds', async () => {
    let elapsed=0;
    const e=embed({empty:true,rendered:'',onWait:({active,ms})=>{
        if (active.translationLanguage) elapsed+=ms;
        return elapsed>=14000?'终于开始说话了':'';
    }});
    e.select('zh-Hans',64);
    await settle();
    assert.equal(e.messages.at(-1).enabled,true);
    assert.ok(!e.messages.some(m=>m.cloudFailed));
});

test('manual cloud can recover when an actual source line arrives after fallback, at most once', async () => {
    let ready=false;
    const e=embed({rendered:'source',respond:()=>({ok:true,text:async()=>ready?vttAtResume:''})});
    e.select('zh-Hans',65);
    await settle();
    assert.equal(e.messages.at(-1).cloudFailed,true);
    const before=e.requests.length;
    ready=true;
    e.show('a new line');
    await settle();
    assert.match(e.messages.at(-1).vtt || '',/恢复后的中文/);
    e.show('next sentence');
    await settle();
    assert.equal(e.requests.length,before+1);
});

test('late cloud recovery does not override a switch to device translation', async () => {
    let ready=false, finish;
    const e=embed({rendered:'source',respond:()=>ready ? new Promise(resolve=>{finish=resolve;}) :
        {ok:true,text:async()=>''}});
    e.select('zh-Hans',66);
    await settle();
    ready=true;
    e.show('a new line');
    await settle();
    assert.equal(typeof finish,'function');
    e.device(67);
    finish({ok:true,text:async()=>vttAtResume});
    await settle();
    assert.ok(!e.messages.some(m=>m.vtt));
});

test('an active original can be translated before the track list becomes available', async () => {
    const e=embed({list:false,raw:false,rendered:'English',initial:{languageCode:'en',kind:'asr'},
        onWait:({active})=>active.translationLanguage?'实际的中文译文':'English'});
    e.select('zh-Hans',68);
    await settle();
    assert.equal(e.messages.at(-1).enabled,true);
    assert.equal(e.requests.length,0);
});

test('a translated track exposed as a language tag still requires visible Chinese text', async () => {
    for (const line of ['原来的英语已翻译','still English']) {
        const e=embed({rendered:line,empty:true,initial:{languageCode:'en',translationLanguage:'zh-Hans'},
            onWait:({active})=>{if(active.translationLanguage) active.translationLanguage='zh-Hans';}});
        e.select('zh-Hans',69);
        await settle();
        assert.equal(Boolean(e.messages.at(-1).enabled),line!=='still English');
        if(line!=='still English') assert.equal(e.requests.length,0);
    }
});

test('JSON metadata, malformed cues and untranslated text do not count as cloud success', async () => {
    const e=embed({rendered:'source',respond:()=>({ok:true,text:async()=>JSON.stringify({name:'中文',events:[
        {tStartMs:0,dDurationMs:0,segs:[{utf8:'错误'}]},
        {tStartMs:0,dDurationMs:1500,segs:[{utf8:'English only'}]}
    ]})})});
    e.select('zh-Hans',70);
    await settle();
    assert.equal(e.messages.at(-1).cloudFailed,true);
    assert.ok(!e.messages.some(m=>m.vtt || m.enabled));
});

test('a rate-limited translation does not keep fetching the same endpoint', async () => {
    const e=embed({rendered:'source',respond:()=>({ok:false,status:429})});
    e.select('zh-Hans',71);
    await settle();
    e.show('next');
    await settle();
    assert.equal(e.requests.length,1);
    assert.ok(e.messages.some(m=>m.cloudFailed && m.issue==='limited'));
});

test('manual Chinese recovers timed text at the start and at resume, without needing a seek', async () => {
    for (const currentTime of [0,2588]) {
        const e=embed({currentTime,rendered:'source',respond:url=>({ok:true,text:async()=>
            url.searchParams.get('fmt')==='json3' ? JSON.stringify({events:[
                {tStartMs:0,dDurationMs:1500,segs:[{utf8:'片头字幕'}]},
                {tStartMs:2588000,dDurationMs:1250,segs:[{utf8:'后续字幕'}]}
            ]}):''})});
        e.select('zh-Hans',72);
        await settle();
        const result=e.messages.at(-1);
        assert.match(result.vtt,/00:00:00.000 --> 00:00:01.500\n片头字幕/);
        assert.match(result.vtt,/00:43:08.000 --> 00:43:09.250\n后续字幕/);
        assert.equal(result.issue,undefined);
    }
});

test('cloud failure descriptions contain no URLs and clear after a successful retry', async () => {
    for (const [status,text,reason] of [[403,'','denied'],[200,'','empty'],[200,'English','untranslated']]) {
        let fail=true;
        const e=embed({rendered:'source',respond:()=>({ok:!fail||status===200,status:fail?status:200,
            text:async()=>fail?text:vttAtResume})});
        e.select('zh-Hans',73);
        await settle();
        assert.equal(e.messages.at(-1).issue,reason);
        assert.ok(!JSON.stringify(e.messages).includes('sig='));
        fail=false;
        e.select('zh-Hans',74);
        await settle();
        assert.match(e.messages.at(-1).vtt,/恢复后的中文/);
        assert.equal(e.messages.at(-1).issue,undefined);
    }
});

test('the automatic cloud retry refreshes an empty response while retaining the original', async () => {
    let ready=false;
    const e=embed({rendered:'source',currentTime:0,respond:(url,options)=>({ok:true,text:async()=>
        ready && options?.cache==='no-cache' ? 'WEBVTT\n\n00:00.000 --> 00:03.000\n开头译文' : ''})});
    e.select('zh-Hans',80,true);
    await settle();
    assert.ok(e.messages.some(m=>m.request===80 && m.cloudFailed));
    ready=true;
    e.select('zh-Hans',81,false,true);
    await settle();
    const results=e.messages.filter(m=>m.request===81);
    assert.ok(results[0].sourceOnly);
    assert.match(results.at(-1).vtt || '',/开头译文/);
    assert.equal(e.changes.at(-1).translationLanguage,undefined);
});

test('a broken original Chinese track cannot trap the automatic cloud retry', async () => {
    for(const languageCode of ['zh-Hans','zh-Hant']) {
        const extra=[{languageCode,baseUrl:'https://www.youtube.com/api/timedtext?v=abc&lang='+languageCode}];
        const e=embed({extra,rendered:'English',respond:url=>({ok:true,text:async()=>
            url.searchParams.get('lang')==='en' && url.searchParams.get('tlang')==='zh-Hans' ? vttAtResume : ''})});
        e.select('zh-Hans',82,true);
        await settle();
        assert.equal(e.changes[0].languageCode,languageCode);
        assert.ok(!e.messages.some(m=>m.vtt || m.enabled));
        e.select('zh-Hans',83,false,true);
        await settle();
        assert.match(e.messages.at(-1).vtt || '',/恢复后的中文/);
    }
});

test('a failed automatic cloud retry does not schedule a third attempt on each source line', async () => {
    const e=embed({rendered:'source',empty:true});
    e.select('zh-Hans',84,false,true);
    await settle();
    assert.equal(e.messages.at(-1).cloudFailed,true);
    const count=e.requests.length;
    e.show('next line');
    await settle();
    assert.equal(e.requests.length,count);
});
