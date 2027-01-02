// Run with node scripts/test-video-gestures.mjs. No network, device or Xcode needed.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { runInNewContext } from 'node:vm';
const read = path => readFileSync(new URL('../SmartTubeIOS/Sources/SmartTubeIOS/' + path, import.meta.url), 'utf8');
const gestures = read('Resources/VideoTouchGestures.js');
const surface = read('Views/Player/TOSPlayerSurfaceTapScript.swift').split('"""')[1];

function fixture(options = {}) {
    let now = 1000, next = 0, x = 450, y = 300, target;
    const messages = [], seeks = [], timers = new Map(), videos = [];
    const events = () => ({
        handlers: {},
        addEventListener(type, fn) { (this.handlers[type] ??= []).push(fn); },
        fire(type, e = {}) { for (const fn of this.handlers[type] ?? []) { fn(e); if (e.stopped) break; } },
    });
    const rect = {width:900, height:600, left:0, right:900, top:0, bottom:600};
    function node() {
        const classes = new Set();
        return {...events(), isConnected:true, style:{}, children:[],
            classList: {contains: s => classes.has(s), add: s => classes.add(s),
                remove: s => classes.delete(s), toggle: (s,v) => v ? classes.add(s) : classes.delete(s)},
            closest: () => null, matches: () => false, getBoundingClientRect: () => rect,
            contains(n) {return this === n || this.children.includes(n);},
            appendChild(n) {this.children.push(n); n.parentNode = this;},
            removeChild(n) { this.children.splice(this.children.indexOf(n), 1); },
            get firstChild() { return this.children[0]; }
        };
    }
    const root = node(), mobile = node(), button = node();
    root.querySelector = () => videos[0];
    root.seekTo = t => seeks.push(t);
    root.showControls = () => {}; root.hideControls = () => {};
    button.closest = s => s.includes('button') ? button : null;
    const settingsButton = node();
    settingsButton.closest = s => s.includes('[role=button]') ? settingsButton : null;
    mobile.closest = s => s === '#player-control-overlay' ? mobile : null;
    const addVideo = () => {
        const video = Object.assign(node(), {
            tagName:'VIDEO', videoWidth:1920, videoHeight:1080, paused:false, readyState:4,
            playbackRate:1.25, volume:0.5, currentTime:100, duration:1200, muted:false,
            closest: s => s.includes('.html5-video-player') ? root : null,
            matches: s => s.includes('video.html5-main-video'),
            pause() {this.paused=true;}, play() {this.paused=false;}
        });
        videos.push(video);
        root.appendChild(video);
        return video;
    };
    const video = addVideo();
    const document = {...events(), body:node(), head:node(), createElement:node,
        querySelectorAll: () => videos, getElementById: id => id === 'movie_player' ? root :
            id === 'player-control-overlay' ? mobile : null,
        exitFullscreen() {this.exited = true;}
    };
    const window = {...events(), document, __nativeYTCallback:{postMessage: s => messages.push(JSON.parse(s))}};
    const setTimer = (fn, ms) => { timers.set(++next,{fn,at:now+ms}); return next; };
    const ctx = {window,document,location:new URL('https://www.youtube.com/embed/example'),console,
        getComputedStyle: () => ({}), Date:{now:()=>now}, setTimeout:setTimer, clearTimeout:id => timers.delete(id),
        setInterval:fn => {window.tick=fn;}, clearInterval:()=>{}};
    runInNewContext(gestures, ctx);
    if (!options.shortsPlayer) runInNewContext(surface,ctx);
    window.__smartTubeSetGestures(options);
    const advance = ms => {
        now += ms;
        for (const [id,item] of timers) if (item.at <= now) {timers.delete(id); item.fn();}
    };
    function emit(type, count=1) {
        const touch = {clientX:x,clientY:y,identifier:1};
        const e = {type,target, ...touch, pointerType:'touch', pointerId:1, button:0, cancelable:true,
            touches:Array(count).fill(touch),changedTouches:[touch],composedPath:()=>[target,document,window],
            preventDefault(){this.prevented=true;},stopImmediatePropagation(){this.stopped=true;}};
        window.fire(type,e);
        if (!e.stopped) document.fire(type,e);
        return e;
    }
    return {ctx,settingsButton,video,addVideo,root,window,document,messages,seeks,advance,button,mobile,emit,
        retarget(el) {target=el;},
        point(px,py,el=video) { x=px; y=py; target=el; },
        start(px=450,py=300,el=video){ x=px; y=py; target=el; return emit('touchstart'); },
        move(px,py=300) {x=px; y=py; return emit('touchmove');},
        end() {return emit('touchend',0);},
        tap(...args) {this.start(...args); advance(60); this.end(); return emit('click',0);},
        get toast() {return document.body.children.at(-1)?.children[1]?.textContent;}
    };
}

test('horizontal movement previews, then seeks once from the original position on release', () => {
    const e=fixture();
    e.start(8); e.move(53); e.move(98);
    assert.deepEqual(e.seeks, []);
    assert.match(e.toast, /\+1:00.*2:40/);
    e.end();
    assert.deepEqual(e.seeks,[160]);
});
test('seek span, beginning and end are clamped, even for short clips', () => {
    const e=fixture({seekFullWidthSeconds:60});
    e.start(); e.move(900); e.end();
    e.video.duration=20; e.video.currentTime=15;
    e.start(); e.move(900); e.end();
    e.start(); e.move(0); e.end();
    assert.deepEqual(e.seeks,[130,19.95,0]);
});
test('no seek for live video, ads, interruptions or a second finger', () => {
    const e=fixture();
    e.video.duration=Infinity;
    e.start(); e.move(900); e.end();
    e.video.duration=1200;
    e.start(); e.move(900); e.root.classList.add('ad-showing'); e.end();
    e.root.classList.remove('ad-showing');
    e.start(); e.move(900); e.emit('touchcancel'); e.end();
    e.start(); e.move(900); e.emit('touchstart',2); e.end();
    assert.deepEqual(e.seeks,[]);
});
test('brightness is local to each touched video and preserves its original filter', () => {
    const e=fixture();
    const second=e.addVideo();
    second.style.filter='contrast(1.1)';
    e.start(160,50,second); e.move(160,600); e.end();
    assert.equal(second.style.filter,'contrast(1.1) brightness(0.150)');
    assert.equal(e.video.style.filter,undefined);
    e.start(160,600,second); e.move(160,50); e.end();
    assert.equal(second.style.filter,'contrast(1.1)');
});
test('volume adjusts and unmutes only in the right third', () => {
    const e=fixture();
    e.video.muted=true;
    e.start(680); e.move(680,60); e.end();
    assert.equal(e.video.muted,false);
    assert.equal(e.video.volume,0.5);
    e.start(680); e.move(680,180); e.end();
    assert.equal(e.video.volume,0.75);
    assert.match(e.toast,/75%/);
});
test('read-only media volume signals a native pan without supplying a system volume', () => {
    const e=fixture();
    Object.defineProperty(e.video,'volume',{get:()=>1,set:()=>{}});
    e.start(750); e.move(750,150); e.end();
    assert.deepEqual(e.messages.filter(m=>'volumePan' in m).map(m=>m.volumePan),[true,false]);
});
test('hold for 550 ms boosts and release restores the previous fractional speed', () => {
    const e=fixture();
    e.start(); e.advance(549); assert.equal(e.video.playbackRate,1.25);
    e.advance(1); assert.equal(e.video.playbackRate,2);
    e.move(464); e.end(); assert.equal(e.video.playbackRate,1.25);
});
test('horizontal hold selects a temporary rate in quarter steps and restores it on release', () => {
    for (const [x,expected] of [[500,2.25],[400,1.75],[0,0.25],[900,4]]) {
        const e=fixture();
        e.start(); e.advance(550); e.move(x);
        assert.equal(e.video.playbackRate,expected);
        assert.match(e.toast,/上滑固定/);
        e.end();
        assert.equal(e.video.playbackRate,1.25);
        assert.deepEqual(e.seeks,[]);
    }
});
test('upward stroke locks the last selected rate, including a direct 2x hold and sideways drift', () => {
    for (const shortsPlayer of [true,false]) {
        for (const [x,expected] of [[450,2],[500,2.25],[350,1.5],[0,0.25],[900,4]]) {
            const e=fixture({shortsPlayer});
            e.start(); e.advance(550);
            if (x!==450) e.move(x);
            const drift = x>450 ? -1 : 1;
            assert.ok(e.move(x+8*drift,275).stopped);
            assert.ok(e.move(x+34*drift,225).stopped);
            assert.ok(e.move(x+60*drift,200).stopped);
            assert.equal(e.video.playbackRate,expected);
            e.end();
            assert.match(e.toast,/已固定/);
            assert.equal(e.video.playbackRate,expected);
            assert.deepEqual(e.seeks,[]);
            e.video.fire('ratechange');
            assert.equal(e.messages.at(-1).rate,expected);
            e.start(); e.advance(550); e.move(600); e.end();
            assert.equal(e.video.playbackRate,expected);
        }
    }
});
test('hold then swipe up works across all three zones without changing volume, brightness or navigating', () => {
    for (const x of [120,450,780]) {
        const e=fixture({shortsPlayer:true});
        e.point(x,300); e.emit('pointerdown');
        e.start(x); e.advance(550);
        e.point(x,230);
        assert.ok(e.emit('pointermove').stopped);
        assert.ok(e.move(x,230).stopped);
        e.emit('pointerup'); e.end();
        assert.equal(e.video.playbackRate,2);
        assert.equal(e.video.volume,0.5);
        assert.ok(!e.video.style.filter);
        assert.deepEqual(e.seeks,[]);
    }
});
test('the speed hint stays visible through a long hold and clears on release or cancellation', () => {
    for (const lock of [false,true]) {
        const e=fixture();
        e.start(); e.advance(550); e.move(500);
        const visible = () => e.document.body.children.at(-1).classList.contains('ytg-show');
        e.advance(3000);
        assert.ok(visible());
        assert.match(e.toast,/2.25× 临时/);
        if (lock) {
            e.move(500,200); e.advance(3000);
            assert.ok(visible());
            assert.match(e.toast,/松手固定 2.25×/);
            e.emit('touchcancel',0);
        } else e.end();
        assert.ok(!visible());
        assert.equal(e.video.playbackRate,1.25);
    }
});
test('fast upward release locks the selected speed even without an intermediate touchmove', () => {
    const e=fixture();
    e.start(); e.advance(550); e.move(600);
    assert.equal(e.video.playbackRate,2.75);
    e.point(607,215); e.end();
    assert.equal(e.video.playbackRate,2.75);
    assert.match(e.toast,/已固定 2.75/);
});
test('a small upward drift or returning to the selection row does not commit the rate', () => {
    for (const height of [24,90]) {
        const e=fixture();
        e.start(); e.advance(550); e.move(550,310); e.move(550,310-height);
        if(height===90) e.move(550,310);
        e.end();
        assert.equal(e.video.playbackRate,1.25);
    }
});
test('cancellation restores speed on second finger, app suspension, source change or system interruption', () => {
    for (const cancel of [e=>e.emit('touchstart',2), e=>e.emit('touchcancel'), e=>e.window.fire('blur'),
        e=>e.window.__smartTubeCancelGestures(), e=>e.video.fire('emptied'),
        e=>{e.document.hidden=true; e.document.fire('visibilitychange');}]) {
        const e=fixture();
        e.start(); e.advance(550); e.move(700); e.move(700,200); cancel(e); e.end();
        assert.equal(e.video.playbackRate,1.25);
    }
});
test('single tap reveals controls, double tap toggles once on both players and mobile sibling surfaces', () => {
    for (const shortsPlayer of [false,true]) {
        const e=fixture({shortsPlayer});
        for (const target of [e.video,e.mobile]) {
            const old=e.video.paused;
            assert.ok(e.tap(400,200,target).stopped);
            assert.equal(e.video.paused,old);
            assert.equal(e.messages.at(-1).controlsVisible,true);
            e.advance(160); e.tap(410,200,target);
            assert.equal(e.video.paused,!old);
        }
    }
});
test('distant taps or taps over 300 ms apart don’t toggle playback', () => {
    const e=fixture();
    e.tap(250); e.tap(450); e.advance(301); e.tap(450);
    assert.equal(e.video.paused,false);
});
test('control strip, menu and caption buttons keep touch events', () => {
    const e=fixture();
    e.video.controls=true;
    for (const [el,y] of [[e.button,100],[e.video,590]]) {
        assert.ok(!e.start(450,y,el).stopped);
        e.advance(600);
        assert.ok(!e.end().stopped);
        assert.equal(e.video.playbackRate,1.25);
    }
});
test('middle vertical movement passes through to Shorts; side drags protect full screen', () => {
    const e=fixture({shortsPlayer:true});
    e.start(); assert.ok(!e.move(450,100).stopped); e.end();
    e.start(200); assert.ok(e.move(200,120).stopped); e.end();
    e.document.exitFullscreen(); assert.ok(!e.document.exited);
    e.start(450,100,e.button); e.document.exitFullscreen(); assert.ok(e.document.exited);
});
test('wide video requests landscape and releases it when orientation changes', () => {
    const e=fixture({autoLandscape:true});
    e.video.videoWidth=720; e.window.tick();
    assert.deepEqual(e.messages.filter(m=>'wide' in m).map(m=>m.wide),[true,false]);
});
test('Shorts tap exposes native controls and a paused clip retains them', () => {
    const e=fixture({shortsPlayer:true});
    e.tap();
    assert.ok(e.video.controls);
    assert.ok(!e.start(430,585).stopped);
    e.end();
    e.advance(3001);
    assert.ok(!e.video.controls);
    e.tap(); e.tap();
    assert.ok(e.video.paused);
    e.advance(3001);
    assert.ok(e.video.controls);
    e.tap(); e.tap();
    e.advance(3001);
    assert.ok(!e.video.controls);
});
test('long press suppresses the context menu and cancels when the target disappears', () => {
    const e=fixture();
    e.start(150); e.advance(550);
    assert.ok(e.emit('contextmenu').prevented);
    e.move(400);
    e.video.isConnected=false;
    e.end();
    assert.equal(e.video.playbackRate,1.25);
    e.advance(800);
    assert.ok(!e.emit('contextmenu').prevented);
});
test('central vertical movement after holding releases temporary speed and does not seek', () => {
    const e=fixture({shortsPlayer:true});
    e.start(); e.advance(550);
    assert.ok(!e.move(458,450).stopped);
    assert.equal(e.video.playbackRate,1.25);
    e.end();
    assert.deepEqual(e.seeks,[]);
});
test('adaptive span uses half the duration with a 30 second floor and a 600 second ceiling', () => {
    const e=fixture();
    for (const duration of [40,300,3600]) {
        e.video.duration=duration; e.video.currentTime=0;
        e.start(); e.move(900); e.end();
    }
    assert.deepEqual(e.seeks,[15,75,300]);
});

test('keyboard playback and seeking work with both normal and Shorts controls', () => {
    for (const shortsPlayer of [false,true]) {
        const e=fixture({shortsPlayer});
        const key=e.window.__smartTubeKeyboard;
        key('toggle');
        assert.equal(e.video.paused,true);
        key('toggle');
        assert.equal(e.video.paused,false);
        key('seek',-10);
        assert.match(e.toast,/1:30/);
        key('seek',10);
        e.video.currentTime=2;
        key('seek',-10);
        e.video.currentTime=1198;
        key('seek',10);
        assert.deepEqual(e.seeks,[90,110,0,1199.95]);
        assert.ok(e.messages.some(m=>m.type==='surfaceTap' && m.controlsVisible));
    }
});
test('keyboard skips leave live streams and advertisements alone', () => {
    const e=fixture();
    e.video.duration=Infinity;
    e.window.__smartTubeKeyboard('seek',5);
    e.video.duration=1200;
    e.root.classList.add('ad-showing');
    e.window.__smartTubeKeyboard('seek',-5);
    e.window.__smartTubeKeyboard('boost');
    assert.deepEqual(e.seeks,[]);
    assert.equal(e.video.playbackRate,1.25);
});
test('right hold restores the actual previous rate without ever seeking', () => {
    for (const event of ['restore','blur','pagehide','pause','ended','emptied','visibilitychange','touch']) {
        const e=fixture();
        const key=e.window.__smartTubeKeyboard;
        key('boost');
        key('boost');
        assert.equal(e.video.playbackRate,2);
        if (event==='restore') key('restore');
        else if (event==='touch') e.start();
        else if (event==='visibilitychange') { e.document.hidden=true; e.document.fire(event); }
        else if (['blur','pagehide'].includes(event)) e.window.fire(event);
        else e.video.fire(event);
        assert.equal(e.video.playbackRate,1.25,event);
        key('restore');
        assert.deepEqual(e.seeks,[]);
    }
});
test('keyboard hold respects pause, faster playback and later manual speed changes', () => {
    const e=fixture();
    const key=e.window.__smartTubeKeyboard;
    e.video.paused=true;
    key('boost');
    assert.equal(e.video.playbackRate,1.25);
    e.video.paused=false;
    e.video.playbackRate=3;
    key('boost');
    assert.equal(e.video.playbackRate,3);
    e.video.playbackRate=1.5;
    key('boost');
    e.video.playbackRate=1.75;
    key('restore');
    assert.equal(e.video.playbackRate,1.75);
});

test('double tap pauses the YouTube player and rejects a delayed restart, but allows a real resume', () => {
    for (const shortsPlayer of [true, false]) {
        const e = fixture({shortsPlayer});
        const commands = [];
        e.root.pauseVideo = () => { commands.push('pause'); e.video.pause(); };
        e.root.playVideo = () => { commands.push('play'); e.video.play(); e.video.fire('play'); };
        e.tap(); e.tap();
        assert.deepEqual(commands, ['pause']);
        e.advance(180);
        e.video.play(); e.video.fire('play');
        assert.equal(e.video.paused, true);
        e.tap(); e.tap();
        assert.deepEqual(commands, ['pause','pause','play']);
        assert.equal(e.video.paused, false);
        e.window.__smartTubeKeyboard('toggle');
        e.tap(300,200,e.button);
        e.video.play(); e.video.fire('play');
        assert.equal(e.video.paused, false);
    }
});

test('real embed polling respects a manual pause at zero and when the page becomes visible', () => {
    for (const shortsPlayer of [true,false]) {
        const e = fixture({shortsPlayer});
        usePlayerPoll(e, shortsPlayer);
        e.window.tick();
        assert.equal(e.video.paused,false);
        e.tap(); e.tap();
        e.advance(1100);
        e.window.tick();
        assert.equal(e.video.paused,true);
        e.video.currentTime = 2588;
        e.document.hidden=true; e.document.fire('visibilitychange');
        e.document.hidden=false; e.document.fire('visibilitychange');
        assert.equal(e.video.paused,true);
        e.window.__smartTubeKeyboard('toggle');
        assert.equal(e.video.paused,false);
        e.window.__smartTubeKeyboard('toggle');
        e.video.fire('emptied');
        e.video.currentTime=0;
        e.window.tick();
        assert.equal(e.video.paused,false);
    }
});

const wrapperOrigin = read('../SmartTubeIOSCore/ShortsEmbedURL.swift').match(/appOrigin = URL\(string: "([^"]+)"/)[1];
const keyboardSource = read('Views/Player/PlayerKeyboard.swift').split('#"""')[1].split('"""#')[0]
    .replace(String.raw`\#(ShortsEmbedURL.appOrigin.absoluteString)`, wrapperOrigin);
function keyboardFrame(wrapper=false) {
    const messages = [], handlers = {};
    const document = {addEventListener: (type, fn) => handlers[type] = fn};
    const window = {...document, webkit:{messageHandlers:{playerKeyboard:{
        postMessage: msg => messages.push({...msg})
    }}}};
    if (wrapper) {
        window.top=window;
        document.embed={src:'https://www.youtube.com/embed/example?autoplay=1'};
        document.getElementById = id => id==='yt' ? document.embed : null;
    }
    runInNewContext(keyboardSource,{window,document,URL,
        location:new URL(wrapper ? wrapperOrigin : 'https://www.youtube.com/embed/example')});
    return {messages, document, emit(type, code, extra={}) {
        const event = {code, type, isTrusted:true, preventDefault(){this.prevented=true;},
            stopImmediatePropagation(){this.stopped=true;}, ...extra};
        handlers[type]?.(event);
        return event;
    }};
}
test('focused WebKit handles Escape before any touch, plus single and held keys', () => {
    const e = keyboardFrame();
    for (const [code,key] of Object.entries({Escape:'back',Space:'toggle',KeyK:'toggle',KeyJ:'rewind',
        KeyL:'forward',ArrowUp:'louder',ArrowDown:'quieter',ArrowLeft:'left',ArrowRight:'right'})) {
        assert.ok(e.emit('keydown',code).stopped);
        assert.ok(e.emit('keydown',code,{repeat:true}).prevented);
        assert.ok(e.emit('keyup',code).stopped);
        assert.deepEqual(e.messages.slice(-3),[{key,phase:'down'},{key,phase:'repeating'},{key,phase:'up'}]);
    }
    e.emit('keydown','',{key:'Escape'});
    assert.deepEqual(e.messages.at(-1),{key:'back',phase:'down'});
    e.emit('keydown','ArrowRight');
    e.emit('blur');
    assert.deepEqual(e.messages.at(-1),{phase:'cancel'});
});
test('the WebKit relay ignores typing, modified, untrusted and background input', () => {
    const e = keyboardFrame();
    for (const extra of [{isTrusted:false},{metaKey:true},{ctrlKey:true},{altKey:true},{shiftKey:true},
        {isComposing:true},{target:{isContentEditable:true}},{target:{closest:()=>true}}]) {
        assert.ok(!e.emit('keydown','Space',extra).stopped);
    }
    e.emit('keydown','KeyA');
    e.document.hidden=true;
    e.emit('keydown','Escape');
    assert.deepEqual(e.messages,[]);
});

test('a synthetic touch click redirected to the newly visible play button stays suppressed', () => {
    const e = fixture();
    e.root.appendChild(e.button);
    e.tap(); e.tap();
    e.retarget(e.button);
    assert.ok(e.emit('click',0).stopped);
    assert.ok(e.window.__smartTubeManuallyPaused(e.video));
    assert.ok(!e.tap(450,300,e.button).stopped);
    e.video.play(); e.video.fire('play');
    assert.equal(e.window.__smartTubeManuallyPaused(e.video),false);
});

function usePlayerPoll(e, shortsPlayer=false, time=0) {
        const file = shortsPlayer ? 'ShortsEmbedJS' : 'TOSPlayerViewModel';
        const poll = read('Views/Player/' + file + '.swift')
            .split('let stateDetectionJS: String = """')[1].split('"""')[0].replaceAll('\\\\','\\');
        e.ctx.MutationObserver = class {observe(){}};
        e.document.querySelector = () => e.video;
        Object.assign(e.video,{buffered:[],currentTime:time,paused:true});
        runInNewContext(poll, e.ctx);
}

test('mini-player pause survives delayed minimize recovery until explicit resume', () => {
    const e = fixture();
    usePlayerPoll(e);
    e.window.tick();
    assert.equal(e.video.paused, false);
    e.window.__smartTubeSetPaused(true);
    e.advance(400);
    e.window.__smartTubeResumeIfAllowed();
    e.window.tick();
    assert.equal(e.video.paused, true);
    e.window.__smartTubeSetPaused(false);
    e.window.tick();
    assert.equal(e.video.paused, false);
});

test('pause intent survives delayed YouTube play, seek, visibility changes and mini-player recovery', () => {
    for (const shortsPlayer of [false,true]) {
        const e=fixture({shortsPlayer});
        usePlayerPoll(e,shortsPlayer);
        e.window.tick();
        e.video.currentTime=2588;
        e.window.tick();
        e.tap(); e.tap();
        assert.equal(e.video.paused,true);
        for (const delay of [900,5000,60000]) {
            e.advance(delay);
            e.video.play(); e.video.fire('playing');
            assert.equal(e.video.paused,true);
            e.video.play(); e.window.tick();
            assert.equal(e.video.paused,true);
        }
        e.tap(450,100,e.settingsButton);
        e.window.__smartTubeKeyboard('seek',10);
        e.video.play(); e.video.fire('play');
        e.window.__smartTubeResumeIfAllowed?.();
        e.document.hidden=true; e.document.fire('visibilitychange');
        e.document.hidden=false; e.document.fire('visibilitychange');
        assert.equal(e.video.paused,true);
        e.window.__smartTubeKeyboard('toggle');
        e.video.fire('playing');
        assert.equal(e.video.paused,false);
        e.tap(); e.tap();
        e.window.__smartTubeSetPaused?.(false);
        if (!shortsPlayer) assert.equal(e.video.paused,false);
    }
});

test('double tap uses playback state at the first touch even if YouTube pauses on its own', () => {
    for (const buttonAppears of [false,true]) {
        const e=fixture();
        e.root.appendChild(e.button);
        e.root.pauseVideo = () => {}; // player acknowledges but ignores pause
        e.tap();
        e.video.pause();
        e.tap(450,300,buttonAppears ? e.button : e.video);
        assert.equal(e.video.paused,true);
        e.advance(2000);
        e.video.play(); e.video.fire('play');
        assert.equal(e.video.paused,true);
        e.tap(450,300,e.button);
        e.video.play(); e.video.fire('play');
        assert.equal(e.video.paused,false);
    }
});

test('startup retries restored progress without restarting an already played, paused video', () => {
    const e=fixture();
    usePlayerPoll(e,false,2588);
    e.document.hidden=true;
    e.window.tick();
    assert.equal(e.video.paused,true);
    e.document.hidden=false;
    e.video.seeking=true;
    e.window.tick();
    assert.equal(e.video.paused,true);
    e.video.seeking=false;
    e.window.tick();
    assert.equal(e.video.paused,false);
    e.window.tick();
    e.video.pause();
    e.window.tick();
    assert.equal(e.video.paused,true);
});

test('app pause blocks startup, and an explicit play permits it again', () => {
    const e=fixture();
    usePlayerPoll(e,false,2588);
    e.window.__smartTubeSetPaused(true);
    e.window.tick();
    e.window.__smartTubeResumeIfAllowed();
    assert.equal(e.video.paused,true);
    e.window.__smartTubeSetPaused(false);
    assert.equal(e.video.paused,false);
});

test('the iPad mute button synchronizes the player and media element, including startup and foreground', () => {
    const e=fixture();
    usePlayerPoll(e,false,2588);
    const calls=[];
    e.root.mute=()=>calls.push('mute');
    e.root.unMute=()=>calls.push('unmute');
    e.video.play();
    e.window.__smartTubeToggleMute();
    e.window.tick();
    e.document.hidden=true; e.document.fire('visibilitychange');
    e.document.hidden=false; e.document.fire('visibilitychange');
    e.window.tick();
    assert.equal(e.video.muted,true);
    assert.deepEqual(calls,['mute']);
    e.window.__smartTubeToggleMute();
    assert.equal(e.video.muted,false);
    assert.equal(e.messages.at(-1).muted,false);
    assert.equal(calls.at(-1),'unmute');
});

test('a page toggling on pointerdown before touchstart cannot reverse a double tap', () => {
    for (const paused of [false, true]) {
        const e = fixture();
        e.video.paused = paused;
        e.retarget(e.video);
        e.emit('pointerdown');
        e.video.paused = !paused;
        e.tap();
        e.tap();
        assert.equal(e.video.paused, !paused);
        assert.equal(e.window.__smartTubeManuallyPaused(e.video), !paused);
    }
});

test('two taps on an already visible central playback button toggle only once', () => {
    for (const paused of [false, true]) {
        const e = fixture();
        e.root.appendChild(e.button);
        e.video.paused = paused;
        assert.ok(!e.tap(450,300,e.button).stopped);
        e.video.paused = !paused; // YouTube handled the first real button click.
        assert.ok(e.tap(450,300,e.button).stopped);
        assert.equal(e.video.paused,!paused);
        assert.equal(e.window.__smartTubeManuallyPaused(e.video),!paused);
    }
});

test('dragging the playhead preserves a pause, and a second video remains independent', () => {
    for (const shortsPlayer of [false,true]) {
        const e = fixture({shortsPlayer});
        e.tap(); e.tap();
        e.start(8); e.move(53); e.move(98); e.end();
        assert.deepEqual(e.seeks, [160]);
        e.video.play(); e.video.fire('playing');
        assert.equal(e.video.paused,true);
        const next = e.addVideo();
        e.window.tick();
        next.play(); next.fire('playing');
        assert.equal(next.paused,false);
        assert.equal(e.video.paused,true);
        e.tap(); e.tap();
        assert.equal(e.video.paused,false);
    }
});

test('second tap never reaches the page in the middle or either side, including a newly revealed play button', () => {
    for (const shortsPlayer of [false,true]) {
        for (const x of [450,120,780]) {
            for (const overlay of [false,true]) {
                const e=fixture({shortsPlayer});
                e.root.appendChild(e.button);
                e.tap(x,300);
                e.advance(100);
                const target = overlay ? e.button : e.video;
                e.retarget(target);
                const leaked = [];
                for (const type of ['pointerdown','touchstart','pointerup','touchend','click','dblclick']) {
                    e.document.addEventListener(type, () => leaked.push(type));
                }
                e.emit('pointerdown'); e.start(x,300,target); e.advance(50);
                e.emit('pointerup'); e.end(); e.emit('click',0); e.emit('dblclick',0);
                assert.deepEqual(leaked,[], 'second tap at x=' + x + ', button=' + overlay);
                assert.equal(e.video.paused,true);
            }
        }
    }
});

test('a fresh vertical swipe in the middle still goes to the page, including after a double tap', () => {
    const e=fixture({shortsPlayer:true});
    e.tap(); e.tap();
    e.retarget(e.video);
    assert.ok(!e.emit('pointerdown').stopped);
    assert.ok(!e.start().stopped);
    assert.ok(!e.move(450,410).stopped);
    assert.ok(!e.emit('pointermove').stopped);
    assert.ok(!e.emit('pointerup').stopped);
    assert.ok(!e.end().stopped);
    assert.equal(e.video.paused,true);
});

test('WebKit click without pointer metadata cannot restart via the center button', () => {
    const e=fixture();
    e.root.appendChild(e.button);
    e.tap(); e.tap();
    const event={target:e.button, clientX:450, clientY:300, detail:2, isTrusted:true,
        cancelable:true, preventDefault(){this.prevented=true;},stopImmediatePropagation(){this.stopped=true;}};
    e.window.fire('click',event);
    assert.ok(event.stopped && event.prevented);
    const accessible = {...event, detail:0, stopped:false, prevented:false};
    e.window.fire('click',accessible);
    assert.ok(!accessible.stopped);
    assert.equal(e.window.__smartTubeManuallyPaused(e.video),false);
});

test('a center double tap is timed at second contact, and a canceled second touch never toggles', () => {
    for (const canceled of [true,false]) {
        const e=fixture();
        e.tap();
        e.advance(270);
        e.emit('pointerdown');
        assert.ok(e.start().stopped);
        e.advance(65);
        e.emit(canceled ? 'pointercancel' : 'pointerup');
        if (canceled) e.emit('touchcancel',0); else e.end();
        assert.equal(e.video.paused,!canceled);
        assert.equal(e.window.__smartTubeManuallyPaused(e.video),!canceled);
    }
});
test('small successive move events accumulate into a slow upward lock after choosing a speed', () => {
    const e=fixture();
    e.start(); e.advance(550); e.move(550);
    for(let y=299; y>=240; y--) e.move(550,y);
    e.end();
    assert.equal(e.video.playbackRate,2.5);
    assert.match(e.toast,/已固定 2.5/);
});

test('a page hold timer started by the first center tap is released before it can change speed', () => {
    for (const shortsPlayer of [false,true]) {
        for (const cancel of [false,true]) {
            const e=fixture({shortsPlayer});
            let pageHold;
            e.document.addEventListener('touchstart', () => {
                pageHold = e.ctx.setTimeout(() => { e.video.playbackRate = 2; }, 500);
            });
            for (const type of ['touchend','touchcancel']) {
                e.document.addEventListener(type, () => e.ctx.clearTimeout(pageHold));
            }
            if (cancel) {
                e.start(); e.emit('touchcancel',0);
            } else {
                e.tap(); e.tap();
                assert.equal(e.video.paused,true);
            }
            e.advance(1000);
            assert.equal(e.video.playbackRate,1.25);
        }
    }
});

test('a double tap with a slow second release never enters speed selection or changes the chosen rate', () => {
    for (const shortsPlayer of [false,true]) {
        for (const x of [120,450,780]) {
            const e=fixture({shortsPlayer});
            e.video.playbackRate=1.75;
            e.tap(x); e.advance(160); e.start(x+4);
            e.advance(600);
            assert.equal(e.video.playbackRate,1.75);
            e.move(x+6,296); e.end();
            assert.equal(e.video.paused,true);
            e.advance(1200);
            assert.equal(e.video.playbackRate,1.75);
            e.tap(x); e.tap(x);
            assert.equal(e.video.paused,false);
            assert.equal(e.video.playbackRate,1.75);
        }
    }
});

test('drag or cancel on a second contact cannot lock 2x, and a later single hold still works', () => {
    for (const cancel of [false,true]) {
        const e=fixture();
        e.tap(); e.start(); e.advance(700);
        if (cancel) e.emit('touchcancel',0);
        else { e.move(450,210); e.end(); }
        assert.equal(e.video.playbackRate,1.25);
        assert.equal(e.video.paused,false);
        e.advance(400); e.start(); e.advance(550);
        assert.equal(e.video.playbackRate,2);
        e.end();
        assert.equal(e.video.playbackRate,1.25);
    }
});

test('second pointerdown just inside the double-tap window cannot become a long press on late touchstart', () => {
    for (const showButton of [false,true]) {
        const e=fixture();
        e.root.appendChild(e.button);
        e.tap(); e.advance(295);
        const target=showButton ? e.button : e.video;
        e.point(450,300,target);
        assert.ok(e.emit('pointerdown').stopped);
        e.advance(30);
        assert.ok(e.start(450,300,target).stopped);
        e.advance(750);
        assert.equal(e.video.playbackRate,1.25);
        assert.ok(e.emit('pointerup').stopped);
        e.end();
        assert.equal(e.video.paused,true);
        assert.equal(e.video.playbackRate,1.25);
    }
});

test('keyboard relay works when the wrapper has focus and reads the current video after a swap', () => {
    const e=keyboardFrame(true);
    assert.ok(e.emit('keydown','Space').stopped);
    e.emit('keyup','Space');
    e.document.embed.src='https://www.youtube.com/embed/second';
    e.emit('keydown','ArrowRight');
    e.emit('blur');
    assert.deepEqual(e.messages,[
        {key:'toggle',phase:'down',videoID:'example'},
        {key:'toggle',phase:'up',videoID:'example'},
        {key:'right',phase:'down',videoID:'second'},
        {phase:'cancel',videoID:'second'}
    ]);
    e.document.embed.src='https://example.org/embed/second';
    assert.ok(!e.emit('keydown','Space').stopped);
    e.document.embed=null;
    assert.ok(!e.emit('keydown','Escape').stopped);
    assert.equal(e.messages.length,4);
});

test('WebKit key values still work when the physical key code is missing', () => {
    for (const wrapper of [true,false]) {
        const e=keyboardFrame(wrapper);
        for (const [key,action] of [[' ','toggle'],['Escape','back'],['ArrowUp','louder'],
            ['ArrowDown','quieter'],['ArrowLeft','left'],['ArrowRight','right'],['k','toggle']]) {
            assert.ok(e.emit('keydown','',{key}).stopped);
            assert.equal(e.messages.at(-1).key,action);
            assert.ok(e.emit('keyup','Unidentified',{key}).stopped);
        }
        assert.ok(!e.emit('keydown','',{key:' ',metaKey:true}).stopped);
        assert.ok(!e.emit('keydown','',{key:' ',target:{isContentEditable:true}}).stopped);
    }
});

test('the ready event and an advancing playhead cannot confirm a frame before presentation', () => {
    const e = fixture();
    let present;
    e.video.requestVideoFrameCallback = fn => { present = fn; };
    usePlayerPoll(e);
    const tick = () => {
        e.window.tick();
        return e.messages.filter(m => m.type === 'tick').at(-1).hasVideoFrame;
    };
    e.video.readyState = 0;
    assert.equal(tick(), false);
    assert.ok(e.messages.some(m => m.type === 'ready'));
    e.video.currentTime = 3;
    e.video.readyState = 4;
    assert.equal(tick(), false);
    present();
    e.document.hidden = true;
    assert.equal(tick(), false);
    e.document.hidden = false;
    e.video.getBoundingClientRect = () => ({width:0, height:0});
    assert.equal(tick(), false);
    e.video.getBoundingClientRect = () => ({width:1024, height:768});
    e.ctx.getComputedStyle = () => ({opacity:'0'});
    assert.equal(tick(), false);
    e.ctx.getComputedStyle = () => ({opacity:'1'});
    assert.equal(tick(), true);
});

test('frame detection without a compositor callback needs both video data and dimensions', () => {
    const e = fixture();
    usePlayerPoll(e);
    e.video.videoWidth = 0;
    e.window.tick();
    e.video.videoWidth = 1920;
    e.video.readyState = 1;
    e.window.tick();
    e.video.readyState = 2;
    e.window.tick();
    assert.deepEqual(e.messages.filter(m => m.type === 'tick').map(m => m.hasVideoFrame), [false,false,true]);
});

test('a nested non-player document cannot claim readiness or report the first frame', () => {
    const e = fixture();
    e.ctx.location = new URL('https://www.youtube.com/other');
    usePlayerPoll(e);
    e.window.tick?.();
    assert.ok(!e.messages.some(m => m.type === 'ready' || m.type === 'tick'));
});
