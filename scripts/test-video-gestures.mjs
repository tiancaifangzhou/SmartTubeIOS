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
    return {ctx,video,addVideo,root,window,document,messages,seeks,advance,button,mobile,emit,
        retarget(el) {target=el;},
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
test('hold-drag selects persistent rates in quarter steps without seeking', () => {
    for (const [x,expected] of [[500,2.25],[400,1.75],[0,0.25],[900,4]]) {
        const e=fixture();
        e.start(); e.advance(550); e.move(x); e.end();
        assert.equal(e.video.playbackRate,expected);
        assert.deepEqual(e.seeks,[]);
        e.video.fire('ratechange');
        assert.equal(e.messages.at(-1).rate,expected);
    }
});
test('cancellation restores speed on second finger, app suspension, source change or system interruption', () => {
    for (const cancel of [e=>e.emit('touchstart',2), e=>e.emit('touchcancel'), e=>e.window.fire('blur'),
        e=>e.window.__smartTubeCancelGestures(), e=>e.video.fire('emptied'),
        e=>{e.document.hidden=true; e.document.fire('visibilitychange');}]) {
        const e=fixture();
        e.start(); e.advance(550); e.move(700); cancel(e); e.end();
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
        const file = shortsPlayer ? 'ShortsEmbedJS' : 'TOSPlayerViewModel';
        const poll = read('Views/Player/' + file + '.swift')
            .split('let stateDetectionJS: String = """')[1].split('"""')[0].replaceAll('\\\\','\\');
        e.ctx.MutationObserver = class {observe(){}};
        e.document.querySelector = () => e.video;
        Object.assign(e.video,{buffered:[],currentTime:0,paused:true});
        runInNewContext(poll, e.ctx);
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

const keyboardSource = read('Views/Player/PlayerKeyboard.swift').split('#"""')[1].split('"""#')[0];
function keyboardFrame() {
    const messages = [], handlers = {};
    const document = {addEventListener: (type, fn) => handlers[type] = fn};
    const window = {...document, webkit:{messageHandlers:{playerKeyboard:{
        postMessage: msg => messages.push({...msg})
    }}}};
    runInNewContext(keyboardSource,{window,document,location:new URL('https://www.youtube.com/embed/example')});
    return {messages, document, emit(type, code, extra={}) {
        const event = {code, type, isTrusted:true, preventDefault(){this.prevented=true;},
            stopImmediatePropagation(){this.stopped=true;}, ...extra};
        handlers[type](event);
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
    assert.ok(!e.tap(450,300,e.button).stopped);
    assert.ok(e.window.__smartTubeManuallyPaused(e.video));
    e.video.play(); e.video.fire('play');
    assert.equal(e.window.__smartTubeManuallyPaused(e.video),false);
});
