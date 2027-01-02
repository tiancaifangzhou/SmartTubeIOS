// Run with node scripts/test-playback-settings.mjs. Execute the production WKUserScript
// with a simulated player whose rendered video can differ from its preferred quality.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { runInNewContext } from 'node:vm';
const read = file => readFileSync(new URL('../SmartTubeIOS/Sources/SmartTubeIOS/Views/Player/' + file,
    import.meta.url), 'utf8');
const script = read('TOSPlaybackSettingsScript.swift').split('#"""')[1].split('"""#')[0];

function fixture(url = 'https://www.youtube.com/embed/bazx80pJEak') {
    const calls = [], messages = [], styles = [], timers = new Set();
    const video = {videoWidth:1280, videoHeight:720};
    const player = {
        getAvailableQualityLevels: () => ['auto','hd720','hd1080','medium','hd1080','unknown'],
        getPlaybackQuality: () => 'hd1080',
        setPlaybackQualityRange: (...args) => calls.push(args),
        querySelector: () => video
    };
    const window = {__nativeYTCallback:{postMessage: s => messages.push(JSON.parse(s))}};
    let now=0;
    runInNewContext(script, {
        window, location:new URL(url), Date:{now:()=>now},
        setInterval: fn => {timers.add(fn); return fn;}, clearInterval: fn => timers.delete(fn),
        document: {getElementById: () => player, querySelector: () => video, createElement: () => ({}),
            head:{appendChild: el => styles.push(el.textContent)}}
    });
    return {player,video,messages,calls,styles,timers,action:window.__smartTubeQuality,
        tick(ms=1000) {now+=ms; timers.forEach(fn=>fn());},
        get last() {return messages.at(-1);}};
}

test('iPad replaces the gear, mute and CC buttons while retaining the caption text and timeline', () => {
    for (const url of ['https://www.youtube.com/watch?v=test','https://example.com/embed/test']) {
        const e=fixture(url);
        assert.equal(e.action,undefined);
        assert.equal(e.styles.length,0);
    }
    const e=fixture();
    assert.match(e.styles[0],/\.ytp-settings-button/);
    assert.match(e.styles[0],/aria-label="设置"/);
    assert.match(e.styles[0],/\.ytp-subtitles-button/);
    assert.match(e.styles[0],/\.ytp-mute-button/);
    assert.match(e.styles[0],/aria-label\^="字幕"/);
    assert.match(e.styles[0],/aria-label\^="取消静音"/);
    assert.doesNotMatch(e.styles[0],/caption-window|captions-text|caption-segment|ytp-progress|ytp-chrome/i);
});

test('only supported resolutions are offered, with the currently rendered resolution shown', () => {
    const e=fixture();
    e.action('open');
    assert.deepEqual(e.last,{type:'playbackQuality',levels:[1080,720,360],current:720,status:''});
    e.action(1080);
    assert.deepEqual(e.calls,[['hd1080','hd1080']]);
    assert.equal(e.last.current,720);
    assert.match(e.last.status,/正在切换/);
    e.video.videoWidth=1920; e.video.videoHeight=1080;
    e.tick();
    assert.equal(e.last.current,1080);
    assert.equal(e.last.status,'');
});

test('ignored quality requests cannot produce a false confirmation', () => {
    const e=fixture();
    e.action('open'); e.action(1080);
    e.tick(13000);
    assert.equal(e.last.current,720);
    assert.match(e.last.status,/尚未确认/);
    e.action(0);
    assert.deepEqual(e.calls.at(-1),['auto','auto']);
    assert.match(e.last.status,/已请求自动/);
});

test('stale or invalid choices are not forwarded, and fallback setter failures are reported', () => {
    const e=fixture();
    e.action('open');
    e.player.getAvailableQualityLevels=()=>['hd720'];
    e.action(1080); e.action('untrusted');
    assert.deepEqual(e.calls,[]);
    assert.match(e.last.status,/失败/);
    e.player.setPlaybackQualityRange=()=>{throw Error('unsupported');};
    e.player.setPlaybackQuality=key=>e.calls.push(key);
    e.action(720);
    assert.deepEqual(e.calls,['hd720']);
    e.player.setPlaybackQuality=()=>false;
    e.action(720);
    assert.match(e.last.status,/失败/);
});

test('auto-only playback is still readable when setters or the list are unavailable', () => {
    const e=fixture();
    delete e.player.setPlaybackQualityRange;
    e.action('open');
    assert.deepEqual(e.last.levels,[]);
    assert.equal(e.last.current,720);
    e.player.getAvailableQualityLevels=()=>{throw Error('unavailable');};
    e.player.setPlaybackQuality=()=>false;
    e.video.videoWidth=480; e.video.videoHeight=854;
    e.tick();
    assert.deepEqual(e.last.levels,[]);
    assert.equal(e.last.current,480);
});

test('only one menu observer at a time and none after closing', () => {
    const e=fixture();
    e.action('open'); e.action('open');
    assert.equal(e.timers.size,1);
    e.tick();
    assert.equal(e.messages.length,2);
    e.action('close');
    e.tick(12000);
    assert.equal(e.timers.size,0);
    assert.equal(e.messages.length,2);
});

test('iPad toolbar keeps the caption entry on the left and settings on the right', () => {
    const toolbar = read('TOSPlayerView.swift').split('private func backButton')[1].split('private func secondaryControlButton')[0];
    assert.match(toolbar,/TOSCaptionMenu[\s\S]+Spacer\(minLength: 0\)[\s\S]+TOSPlaybackSettingsButton/);
    assert.equal(toolbar.match(/TOSCaptionMenu/g).length,1);
    assert.doesNotMatch(read('TOSPlaybackSettings.swift'),/字幕|CaptionMenu/);
    assert.doesNotMatch(read('TOSPlayerViewModel+Captions.swift'),/齿轮菜单/);
    assert.doesNotMatch(read('ShortsEmbedPlayerViewModel.swift'),/TOSPlaybackSettingsScript/);
});

test('quality details can provide choices without a level list; no video means no confirmed resolution', () => {
    const e=fixture();
    e.player.getAvailableQualityLevels=()=>[];
    e.player.getAvailableQualityData=()=>[{quality:'hd1080'}, {quality:'medium'}, null];
    e.video.videoWidth=e.video.videoHeight=0;
    e.action('open');
    assert.deepEqual(e.last.levels,[1080,360]);
    e.action(1080);
    assert.equal(e.last.current,0);
    assert.match(e.last.status,/正在切换/);
});
