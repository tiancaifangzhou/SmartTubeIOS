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
    let now=0, observe;
    runInNewContext(script, {
        window, location:new URL(url), Date:{now:()=>now},
        MutationObserver: class { constructor(fn) { observe = fn; } observe() {} },
        setInterval: fn => {timers.add(fn); return fn;}, clearInterval: fn => timers.delete(fn),
        document: {getElementById: () => player, querySelector: () => video, querySelectorAll: () => [], createElement: () => ({}),
            head:{appendChild: el => { el.isConnected = true; styles.push(el.textContent); }}}
    });
    return {player,video,messages,calls,styles,timers,observe,action:window.__smartTubeQuality,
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

test('iPhone and iPad toolbar keeps the caption entry on the left and settings on the right', () => {
    const toolbar = read('TOSPlayerView.swift').split('private func backButton')[1].split('private func secondaryControlButton')[0];
    assert.doesNotMatch(toolbar,/userInterfaceIdiom/);
    const setup=read('TOSPlayerViewModel.swift').split('VideoGestureState.install')[1].split('TOSPlayerSurfaceTapScript.source')[0];
    assert.doesNotMatch(setup,/userInterfaceIdiom/);
    assert.match(setup,/TOSShareBridge.install[\s\S]+TOSPlaybackSettingsScript.source/);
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

test('mobile CC icons, title-only controls and buttons inserted later are removed independently of captions', () => {
    const e=fixture();
    assert.match(e.styles[0], /\.player-cc-icon/);
    assert.match(e.styles[0], /title\*="字幕"/);
    assert.match(e.styles[0], /display:none!important/);
    assert.match(e.styles[0], /webkit-media-controls-toggle-closed-captions-button/);
    const marked=[];
    const node = (textContent,button) => ({nodeType:1,textContent,matches:()=>button,querySelectorAll:()=>[],
        setAttribute:key=>marked.push([key,textContent])});
    e.observe([{addedNodes:[node('CC',true),node('CC',false),node('分享',true),node('字幕内容',false)]}]);
    assert.deepEqual(marked,[['data-smarttube-cc','CC']]);
});

const shareScript = read('TOSShareBridge.swift').split('#"""')[1].split('"""#')[0];
function shareFrame(url='https://www.youtube.com/embed/bazx80pJEak') {
    const messages=[];
    let click;
    const window={innerWidth:1024,innerHeight:768,webkit:{messageHandlers:{shareVideo:{
        postMessage:m=>messages.push({...m})
    }}}, addEventListener:(name,fn,capture)=>{if(name==='click' && capture) click=fn;}};
    const document={hidden:false};
    runInNewContext(shareScript,{window,document,location:new URL(url)});
    function tap(label, selector='#movie_player', extra={}) {
        const control={getAttribute:key=>key==='aria-label'?label:null,
            closest:s=>s.split(', ').includes(selector)?control:null,
            getBoundingClientRect:()=>({left:32,top:648,width:64,height:48})};
        const event={button:0,isTrusted:true,target:{closest:()=>control},
            preventDefault(){this.prevented=true;},stopImmediatePropagation(){this.stopped=true;},...extra};
        click?.(event);
        return !!event.prevented && !!event.stopped;
    }
    return {document,tap,messages};
}

test('an iOS share tap hands only the button position to the native share sheet', () => {
    const e=shareFrame();
    for(const [label,selector] of [['分享','#movie_player'],['Share video','#player-control-overlay'],
        ['','.ytp-share-button'],['service','.ytp-share-panel-service-button']]) {
        assert.equal(e.tap(label,selector),true);
        assert.deepEqual(e.messages.at(-1),{x:0.0625,y:0.875});
    }
    assert.equal(e.messages.length,4);
});

test('copy link, unrelated buttons, synthetic taps and non-player frames are not intercepted', () => {
    const e=shareFrame();
    assert.equal(e.tap('复制链接','.ytp-share-panel-service-button'),false);
    assert.equal(e.tap('Copy link','ytm-share-target-renderer'),false);
    assert.equal(e.tap('暂停'),false);
    assert.equal(e.tap('分享','#unrelated'),false);
    assert.equal(e.tap('分享','#movie_player',{isTrusted:false}),false);
    assert.equal(e.tap('分享','#movie_player',{button:2}),false);
    e.document.hidden=true;
    assert.equal(e.tap('Share'),false);
    assert.deepEqual(e.messages,[]);
    for(const url of ['https://example.com/embed/bazx80pJEak','https://www.youtube.com/watch?v=bazx80pJEak'])
        assert.equal(shareFrame(url).tap('分享'),false);
});
