/* Jarvis website: language choice, scroll story, interactive toolbar demos. Vanilla JS. */
(function () {
  'use strict';

  var $ = function (s, r) { return (r || document).querySelector(s); };
  var $$ = function (s, r) { return Array.prototype.slice.call((r || document).querySelectorAll(s)); };

  /* ---------- Language: the switch is plain links; remember the choice ---------- */

  $$('.lang a[data-lang]').forEach(function (a) {
    a.addEventListener('click', function (ev) {
      try { localStorage.setItem('jarvis-lang', a.getAttribute('data-lang')); } catch (e) { /* private mode */ }
      if (location.hash) { ev.preventDefault(); location.href = a.getAttribute('href') + location.hash; }
    });
  });

  /* ---------- Story setup ---------- */

  var story = $('#story');
  var mockEl = $('#mock');
  if (!story || !mockEl) return;
  var M = JSON.parse(mockEl.textContent);

  var reduceMQ = window.matchMedia('(prefers-reduced-motion: reduce)');
  var mobileMQ = window.matchMedia('(max-width: 720px)');
  var reduced = reduceMQ.matches;

  var pin = $('.story-pin', story);
  var stageWrap = $('#stageWrap');
  var stage = $('#stage');
  var screen = $('#screen');
  var keys = $('#keys');
  var jvWrap = $('#jvWrap');
  var jv = $('#jv');
  var msgs = $('#msgs');
  var msgsIn = $('#msgsIn');
  var card = $('#card');
  var attach = $('#attach');
  var input = $('#input');
  var inputText = $('#inputText');
  var ph = $('#ph');
  var send = $('#send');
  var toolbar = $('#toolbar');
  var toolTip = $('#toolTip');
  var tryHint = $('#tryHint');
  var caps = $$('.cap', story);
  var demoCaption = $('#demoCaption');
  var claudeWin = $('#claudeWin');
  var cwUser = $('#cwUser');
  var cwAi = $('#cwAi');
  var cwMsgs = $('#cwMsgs');
  var doc = $('#doc');
  var chartWin = $('#chartWin');
  var sel = $('#sel');
  var shot = $('#shot');
  var shotRect = $('#shotRect');
  var shotSize = $('#shotSize');
  var cursor = $('#cursor');
  var wall = $('.wall', screen);
  var menubar = $('.menubar', screen);
  var modelPill = $('#modelPill');
  var modelBox = $('#modelBox');
  var tools = $$('.tbtn', toolbar);

  var LAYOUT = {
    d: { W: 1120, H: 680, jvW: 560, compH: 102, expH: 360, pillW: 150, pillH: 40, shift: 0 },
    m: { W: 380, H: 600, jvW: 296, compH: 102, expH: 300, pillW: 120, pillH: 36, shift: 30 }
  };
  var L = LAYOUT.d;
  var scale = 1;

  var ICON = {
    x: '<svg viewBox="0 0 24 24"><path d="M7 7l10 10M17 7 7 17"/></svg>',
    quote: '<svg viewBox="0 0 24 24"><path d="M4 7h16M4 12h16M4 17h10"/></svg>',
    cross: '<svg viewBox="0 0 24 24"><path d="M12 2v8M12 14v8M2 12h8M14 12h8"/></svg>',
    ibeam: '<svg viewBox="0 0 24 24"><path d="M9 4c2 0 3 1 3 2v12c0 1-1 2-3 2M15 4c-2 0-3 1-3 2v12c0 1 1 2 3 2M10 12h4"/></svg>'
  };

  /* ---------- Small helpers ---------- */

  function clamp(v, a, b) { return v < a ? a : v > b ? b : v; }
  function seg(p, a, b) { return clamp((p - a) / (b - a), 0, 1); }
  function lerp(a, b, t) { return a + (b - a) * t; }
  function ease(t) { return t < 0.5 ? 4 * t * t * t : 1 - Math.pow(-2 * t + 2, 3) / 2; }
  function el(tag, cls, text) {
    var e = document.createElement(tag);
    if (cls) e.className = cls;
    if (text != null) e.textContent = text;
    return e;
  }
  // Position of an element inside the (scaled) screen, in screen points.
  function local(node) {
    var s = screen.getBoundingClientRect();
    var r = node.getBoundingClientRect();
    return { x: (r.left - s.left) / scale, y: (r.top - s.top) / scale, w: r.width / scale, h: r.height / scale };
  }

  /* ---------- The streamed answer: one span per word ---------- */

  function buildRich(blocks, into) {
    var words = [];
    var items = [];
    var list = null;
    blocks.forEach(function (b) {
      var host;
      if (b.li) {
        if (!list) { list = el('ul'); into.appendChild(list); }
        host = el('li');
        host.dataset.first = String(words.length);
        list.appendChild(host);
        items.push(host);
      } else {
        list = null;
        host = el('p');
        into.appendChild(host);
      }
      (b.li || b.p).forEach(function (segm) {
        var parent = segm[1] ? host.appendChild(el('strong')) : host;
        segm[0].split(/(\s+)/).forEach(function (tok) {
          if (!tok) return;
          if (/^\s+$/.test(tok)) { parent.appendChild(document.createTextNode(tok)); return; }
          var w = el('span', 'w', tok);
          parent.appendChild(w);
          words.push(w);
        });
      });
    });
    return {
      words: words,
      shown: -1,
      show: function (n) {
        if (n === this.shown) return;
        this.shown = n;
        for (var i = 0; i < words.length; i++) words[i].classList.toggle('h', i >= n);
        items.forEach(function (li) { li.classList.toggle('h', +li.dataset.first >= n); });
      }
    };
  }

  // Base conversation (driven by scroll).
  var userMsg = el('div', 'm-user');
  var userBubble = el('div', 'gc bubble', M.q);
  userMsg.appendChild(userBubble);
  var aiMsg = el('div', 'm-ai');
  var answer = buildRich(M.answer, aiMsg);
  var status = el('div', 'status');
  status.hidden = true;
  status.innerHTML = '<span class="dots"><i></i><i></i><i></i></span><span class="st"></span>';
  var statusText = $('.st', status);
  statusText.textContent = M.thinking;
  msgsIn.textContent = '';
  msgsIn.appendChild(userMsg);
  msgsIn.appendChild(aiMsg);
  msgsIn.appendChild(status);

  // Claude window content for the hand-over demo.
  cwUser.textContent = M.q;
  cwAi.textContent = M.answer[0].p.map(function (s) { return s[0]; }).join('');

  /* ---------- Model box ---------- */

  var modelIndex = 2;
  var stops = M.models.map(function (m, i) {
    var b = el('button', 'ms-stop');
    b.type = 'button';
    b.setAttribute('role', 'radio');
    b.setAttribute('aria-label', m[0] + ', ' + m[1]);
    b.addEventListener('click', function () { setModel(i, true); });
    $('#ms').appendChild(b);
    return b;
  });
  function setModel(i, focus) {
    modelIndex = i;
    var f = i / (M.models.length - 1);
    var pos = 'calc(14px + (100% - 28px) * ' + f + ')';
    $('#msThumb').style.left = pos;
    $('#msFill').style.width = 'calc(' + pos + ' + 14px)';
    $('#mbName').textContent = M.models[i][0];
    $('#mbHint').textContent = M.models[i][1];
    $('#pillName').textContent = M.models[i][0];
    stops.forEach(function (b, j) {
      b.style.left = 'calc(14px + (100% - 28px) * ' + (j / (M.models.length - 1)) + ')';
      b.classList.toggle('on', j <= i);
      b.setAttribute('aria-checked', j === i ? 'true' : 'false');
      b.tabIndex = j === i ? 0 : -1;
    });
    if (focus) stops[i].focus();
  }
  setModel(2, false);
  function openModelBox(open) {
    modelBox.classList.toggle('open', open);
    modelPill.setAttribute('aria-expanded', open ? 'true' : 'false');
    if (open) stops[modelIndex].focus();
  }
  modelPill.addEventListener('click', function () { openModelBox(!modelBox.classList.contains('open')); });
  modelBox.addEventListener('keydown', function (ev) {
    var d = ev.key === 'ArrowRight' || ev.key === 'ArrowUp' ? 1 : ev.key === 'ArrowLeft' || ev.key === 'ArrowDown' ? -1 : 0;
    if (d) { ev.preventDefault(); setModel(clamp(modelIndex + d, 0, M.models.length - 1), true); }
    if (ev.key === 'Escape' || ev.key === 'Enter') { ev.preventDefault(); openModelBox(false); modelPill.focus(); }
  });
  document.addEventListener('click', function (ev) {
    if (modelBox.classList.contains('open') && !modelBox.contains(ev.target) && !modelPill.contains(ev.target)) openModelBox(false);
  });

  /* ---------- Layout and scale ---------- */

  function layout() {
    L = mobileMQ.matches ? LAYOUT.m : LAYOUT.d;
    var w = stageWrap.clientWidth;
    var h = reduced ? Math.min(window.innerHeight * 0.8, 900) : stageWrap.clientHeight;
    scale = Math.max(0.2, Math.min(w / L.W, h / L.H));
    stage.style.width = Math.round(L.W * scale) + 'px';
    stage.style.height = Math.round(L.H * scale) + 'px';
    screen.style.transform = 'scale(' + scale + ')';
  }

  /* ---------- Scroll-driven render ---------- */

  var cache = {};
  function put(key, val, fn) { if (cache[key] !== val) { cache[key] = val; fn(val); } }
  var demoActive = false;
  var tried = false;
  var interactive = false;

  function setPh(key) { ph.textContent = M.ph[key]; }
  function setInput(text) {
    inputText.textContent = text;
    input.classList.toggle('empty', !text);
  }

  function render(p) {
    var k = 1 - seg(p, 0.15, 0.21);
    var a0 = seg(p, 0.105, 0.135);
    var a = ease(seg(p, 0.12, 0.21));
    var typed = Math.round(seg(p, 0.23, 0.35) * M.q.length);
    var sent = p >= 0.37;
    var e = ease(seg(p, 0.37, 0.45));
    var think = sent && p < 0.48;
    var words = Math.floor(seg(p, 0.48, 0.62) * answer.words.length);
    var streaming = sent && p < 0.62;
    var t = ease(seg(p, 0.65, 0.73));
    var inter = p >= 0.72;
    var cap = p < 0.2 ? 0 : p < 0.63 ? 1 : p < 0.72 ? 2 : 3;

    if (!inter && demoActive) resetDemo();

    put('k', k, function (v) {
      keys.style.opacity = v;
      keys.style.transform = 'translate(-50%, calc(-50% + ' + ((1 - v) * -16) + 'px)) scale(' + (0.96 + 0.04 * v) + ')';
      keys.style.visibility = v > 0 ? 'visible' : 'hidden';
    });
    put('press', p > 0.075 && k > 0, function (v) { keys.classList.toggle('down', v); });

    var w = lerp(L.pillW, L.jvW, a);
    var h = lerp(L.pillH, L.compH, a) + (L.expH - L.compH) * e;
    put('jvW', w + '|' + h, function () {
      jvWrap.style.width = w + 'px';
      jvWrap.style.height = h + 'px';
    });
    put('jvT', a0 + '|' + a + '|' + t + '|' + L.shift, function () {
      jvWrap.style.opacity = a0;
      jvWrap.style.visibility = a0 > 0 ? 'visible' : 'hidden';
      jvWrap.style.transform = 'translateX(calc(-50% + ' + (L.shift * t) + 'px)) translateY(' + ((1 - a) * 18) + 'px)';
    });
    put('e', e, function (v) { jv.style.setProperty('--e', v); });
    put('cardO', seg(a, 0.55, 1), function (v) { card.style.opacity = v; });

    if (!demoActive) {
      put('typed', sent ? -1 : typed, function (v) {
        setInput(v > 0 ? M.q.slice(0, v) : '');
        send.classList.toggle('ready', v > 0);
      });
      put('ph', sent ? 'reply' : 'bar', setPh);
    }
    put('sent', sent, function (v) { userMsg.classList.toggle('h', !v); });
    put('think', think, function (v) { status.hidden = !v; });
    answer.show(sent ? words : 0);
    put('stream', streaming, function (v) {
      card.classList.toggle('streaming', v);
      send.classList.toggle('stop', v);
    });

    put('t', t, function (v) {
      toolbar.style.opacity = v;
      toolbar.style.visibility = v > 0 ? 'visible' : 'hidden';
      toolbar.style.transform = 'translateX(' + ((v - 1) * 110) + 'px)';
    });
    put('inter', inter, function (v) {
      interactive = v;
      toolbar.inert = !v;
      modelPill.inert = !v;
      modelPill.tabIndex = v ? 0 : -1;
      if (!v) openModelBox(false);
      updateHint();
    });
    put('cap', cap, function (v) { caps.forEach(function (c, i) { c.classList.toggle('on', i === v); }); });
  }

  function updateHint() {
    var on = interactive && !tried;
    toolbar.classList.toggle('hint', on);
    tryHint.classList.toggle('on', on && !toolTip.classList.contains('on'));
  }

  var target = 0;
  var current = 0;
  var raf = 0;
  var visible = false;

  function measure() {
    var r = story.getBoundingClientRect();
    var total = story.offsetHeight - pin.offsetHeight;
    target = total > 0 ? clamp(-r.top / total, 0, 1) : 1;
  }
  function tick() {
    raf = 0;
    var d = target - current;
    current = Math.abs(d) < 0.0004 ? target : current + d * 0.2;
    render(current);
    if (current !== target) raf = requestAnimationFrame(tick);
  }
  function onScroll() {
    if (reduced || !visible) return;
    measure();
    if (!raf) raf = requestAnimationFrame(tick);
  }

  function refresh() {
    reduced = reduceMQ.matches;
    resetDemo();
    cache = {};
    layout();
    if (reduced) { current = target = 1; render(1); return; }
    measure();
    current = target;
    render(current);
  }

  if ('IntersectionObserver' in window) {
    new IntersectionObserver(function (entries) {
      visible = entries[0].isIntersecting;
      if (visible) onScroll();
      else if (!reduced) { measure(); current = target; render(current); }
    }, { rootMargin: '100px 0px' }).observe(story);
  } else {
    visible = true;
  }
  window.addEventListener('scroll', onScroll, { passive: true });
  var resizeTimer = 0;
  window.addEventListener('resize', function () {
    clearTimeout(resizeTimer);
    resizeTimer = setTimeout(refresh, 120);
  });
  function onMQ() { refresh(); }
  if (reduceMQ.addEventListener) { reduceMQ.addEventListener('change', onMQ); mobileMQ.addEventListener('change', onMQ); }

  /* ---------- Demo engine: cancellable, replayable, no loops ---------- */

  var CANCEL = { cancelled: true };
  var runId = 0;
  var anims = [];
  var extras = [];

  function alive(id) { if (id !== runId) throw CANCEL; }
  function wait(ms, id) {
    return new Promise(function (res, rej) {
      setTimeout(function () { if (id === runId) res(); else rej(CANCEL); }, reduced ? 0 : ms);
    });
  }
  function tween(ms, fn, id, easing) {
    var ez = easing || ease;
    if (reduced) { fn(1); return Promise.resolve(); }
    return new Promise(function (res, rej) {
      var t0 = performance.now();
      (function step(now) {
        if (id !== runId) { rej(CANCEL); return; }
        var f = clamp((now - t0) / ms, 0, 1);
        fn(ez(f));
        if (f < 1) requestAnimationFrame(step); else res();
      })(t0);
    });
  }
  function animate(node, frames, opts, id) {
    if (reduced || !node.animate) return Promise.resolve();
    var an = node.animate(frames, opts);
    anims.push(an);
    return an.finished.then(function () { alive(id); }, function () { throw CANCEL; });
  }
  function extra(node) { extras.push(node); return node; }

  function setTool(name, on) {
    tools.forEach(function (b) { if (b.dataset.tool === name) b.classList.toggle('active', on); });
  }
  function press(btn) {
    btn.classList.add('press');
    setTimeout(function () { btn.classList.remove('press'); }, 160);
  }

  function resetDemo() {
    runId++;
    demoActive = false;
    anims.forEach(function (a) { try { a.cancel(); } catch (e) { /* already gone */ } });
    anims = [];
    extras.forEach(function (n) { if (n.parentNode) n.parentNode.removeChild(n); });
    extras = [];
    msgsIn.appendChild(status);
    attach.classList.remove('has');
    attach.textContent = '';
    jv.classList.remove('live');
    msgs.classList.remove('dim');
    tools.forEach(function (b) { b.classList.remove('active'); });
    claudeWin.classList.remove('show', 'filled');
    shot.classList.remove('on');
    shotRect.classList.remove('flash');
    cursor.classList.remove('on');
    sel.style.backgroundSize = '0% 100%';
    status.hidden = true;
    statusText.textContent = M.thinking;
    demoCaption.textContent = '';
    delete cache.typed; delete cache.ph; delete cache.stream; delete cache.think;
    card.classList.remove('streaming');
    send.classList.remove('stop');
  }

  function moveCursor(x, y) { cursor.style.transform = 'translate(' + x + 'px,' + y + 'px)'; }

  // A crisp miniature of parts of the desktop (real DOM clones, scaled down).
  function miniature(sources, region, w, h) {
    var box = el('div', 'mini');
    box.style.width = w + 'px';
    box.style.height = h + 'px';
    var k = Math.max(w / region.w, h / region.h);
    var inner = el('div');
    inner.style.position = 'absolute';
    inner.style.left = '0';
    inner.style.top = '0';
    inner.style.width = region.w + 'px';
    inner.style.height = region.h + 'px';
    inner.style.transformOrigin = '0 0';
    inner.style.transform = 'scale(' + k + ')';
    sources.forEach(function (src) {
      var r = local(src);
      var c = src.cloneNode(true);
      c.removeAttribute('id');
      $$('[id]', c).forEach(function (n) { n.removeAttribute('id'); });
      c.style.position = 'absolute';
      c.style.left = (r.x - region.x) + 'px';
      c.style.top = (r.y - region.y) + 'px';
      c.style.width = r.w + 'px';
      c.style.height = r.h + 'px';
      c.style.margin = '0';
      c.style.transform = 'none';
      c.style.opacity = '1';
      c.style.visibility = 'visible';
      inner.appendChild(c);
    });
    box.appendChild(inner);
    return box;
  }

  // Fly a ghost from one screen rect to another, with a little lift on the way.
  function fly(ghost, from, to, id, ms, lift) {
    if (reduced) return Promise.resolve();
    ghost.classList.add('ghost');
    ghost.style.left = from.x + 'px';
    ghost.style.top = from.y + 'px';
    ghost.style.width = from.w + 'px';
    ghost.style.height = from.h + 'px';
    screen.appendChild(extra(ghost));
    var s = to.w / from.w;
    var dx = to.x + to.w / 2 - from.x - (from.w * s) / 2;
    var dy = to.y + to.h / 2 - from.y - (from.h * s) / 2;
    return animate(ghost, [
      { transform: 'translate(0px,0px) scale(1)', opacity: 1 },
      { transform: 'translate(' + dx * 0.45 + 'px,' + (dy * 0.45 - lift) + 'px) scale(' + (1 + s) / 2 + ')', opacity: 1, offset: 0.5 },
      { transform: 'translate(' + dx + 'px,' + dy + 'px) scale(' + s + ')', opacity: 0.0 }
    ], { duration: ms, easing: 'cubic-bezier(.45,.05,.2,1)', fill: 'forwards' }, id);
  }

  function addChip(node) {
    node.classList.add('chip', 'pre');
    var x = el('span', 'chip-x');
    x.innerHTML = ICON.x;
    node.appendChild(x);
    attach.appendChild(node);
    attach.classList.add('has');
    return node;
  }

  function typeInto(text, id) {
    var n = 0;
    return new Promise(function (res, rej) {
      (function next() {
        if (id !== runId) { rej(CANCEL); return; }
        n++;
        setInput(text.slice(0, n));
        send.classList.add('ready');
        if (n >= text.length || reduced) { setInput(text); res(); return; }
        setTimeout(next, 34);
      })();
    });
  }

  var DEMOS = {
    handover: async function (id, btn) {
      claudeWin.classList.add('show');
      await wait(420, id);
      var from = local(msgs);
      var to = local(cwMsgs);
      to.h = Math.max(to.h, 60);
      var ghost = el('div', 'ghost-chat');
      ghost.appendChild(msgsIn.cloneNode(true)).removeAttribute('id');
      msgs.classList.add('dim');
      var flight = fly(ghost, from, to, id, 1050, 50);
      await wait(760, id);
      claudeWin.classList.add('filled');
      await flight;
      msgs.classList.remove('dim');
    },

    area: async function (id, btn) {
      setTool('area', true);
      var c = local(chartWin);
      var r = { x: c.x - 8, y: c.y + 26, w: c.w + 16, h: c.h - 18 };
      shot.classList.add('on');
      shotRect.style.left = r.x + 'px';
      shotRect.style.top = r.y + 'px';
      shotRect.style.width = '0px';
      shotRect.style.height = '0px';
      shotSize.textContent = '';
      cursor.innerHTML = ICON.cross;
      cursor.classList.add('on');
      var sx = r.x - 60, sy = r.y + 70;
      await tween(500, function (f) { moveCursor(lerp(sx, r.x, f), lerp(sy, r.y, f)); }, id);
      await wait(120, id);
      await tween(950, function (f) {
        var w = r.w * f, h = r.h * f;
        shotRect.style.width = w + 'px';
        shotRect.style.height = h + 'px';
        shotSize.textContent = Math.round(w * 2) + ' × ' + Math.round(h * 2);
        moveCursor(r.x + w, r.y + h);
      }, id);
      await wait(180, id);
      shotRect.classList.add('flash');
      await wait(260, id);
      cursor.classList.remove('on');
      var sources = [wall, doc, chartWin];
      var ghost = el('div', 'ghost-img');
      ghost.appendChild(miniature(sources, r, r.w, r.h));
      shot.classList.remove('on');
      shotRect.classList.remove('flash');
      var cw = Math.round(clamp(50 * r.w / r.h, 56, 96));
      var chip = el('div', 'chip-img');
      chip.appendChild(miniature(sources, r, cw, 50));
      addChip(chip);
      setPh('attach');
      await wait(380, id);
      await fly(ghost, r, local(chip), id, 800, 30);
      chip.classList.remove('pre');
      setTool('area', false);
    },

    live: async function (id, btn) {
      setTool('live', true);
      jv.classList.add('live');
      setPh('live');
      await wait(800, id);
      await typeInto(M.liveQ, id);
      await wait(300, id);
      setInput('');
      send.classList.remove('ready');
      var u = extra(el('div', 'm-user'));
      var thumbH = Math.round(124 * L.H / L.W);
      var th = el('div', 'm-thumb');
      th.appendChild(miniature([wall, menubar, doc, chartWin], { x: 0, y: 0, w: L.W, h: L.H }, 124, thumbH));
      u.appendChild(th);
      u.appendChild(el('div', 'gc bubble', M.liveQ));
      var ai = extra(el('div', 'm-ai'));
      var rich = buildRich([{ p: [[M.liveA]] }], ai);
      rich.show(0);
      msgsIn.appendChild(u);
      msgsIn.appendChild(ai);
      msgsIn.appendChild(status);
      animate(u, [{ opacity: 0, transform: 'translateY(10px)' }, { opacity: 1, transform: 'none' }], { duration: 350, easing: 'ease-out' }, id).catch(function () {});
      statusText.textContent = M.looking;
      status.hidden = false;
      card.classList.add('streaming');
      send.classList.add('stop');
      await wait(1500, id);
      statusText.textContent = M.thinking;
      await wait(800, id);
      status.hidden = true;
      for (var i = 1; i <= rich.words.length; i++) {
        rich.show(i);
        await wait(48, id);
      }
      card.classList.remove('streaming');
      send.classList.remove('stop');
    },

    mark: async function (id, btn) {
      setTool('mark', true);
      await wait(300, id);
      var rects = Array.prototype.map.call(sel.getClientRects(), function (r) {
        var s = screen.getBoundingClientRect();
        return { x: (r.left - s.left) / scale, y: (r.top - s.top) / scale, w: r.width / scale, h: r.height / scale };
      });
      var total = rects.reduce(function (n, r) { return n + r.w; }, 0);
      function at(f) {
        var d = f * total;
        for (var i = 0; i < rects.length; i++) {
          if (d <= rects[i].w || i === rects.length - 1) return { x: rects[i].x + Math.min(d, rects[i].w), y: rects[i].y + rects[i].h / 2 };
          d -= rects[i].w;
        }
      }
      cursor.innerHTML = ICON.ibeam;
      cursor.classList.add('on');
      var start = at(0);
      await tween(450, function (f) { moveCursor(lerp(start.x + 40, start.x, f), lerp(start.y + 50, start.y, f)); }, id);
      await wait(120, id);
      await tween(1300, function (f) {
        sel.style.backgroundSize = (f * 100) + '% 100%';
        var q = at(f);
        moveCursor(q.x, q.y);
      }, id, function (f) { return f; });
      await wait(260, id);
      cursor.classList.remove('on');
      var text = sel.textContent;
      var chip = el('div', 'gc chip-quote');
      chip.innerHTML = ICON.quote;
      chip.appendChild(el('span', '', text));
      addChip(chip);
      setPh('attach');
      var ghost = el('div', 'gc chip-quote ghost-quote');
      ghost.innerHTML = ICON.quote;
      ghost.appendChild(el('span', '', text));
      await wait(380, id);
      var to = local(chip);
      var from = { x: rects[0].x, y: rects[0].y - 4, w: to.w, h: to.h };
      await fly(ghost, from, to, id, 750, 40);
      chip.classList.remove('pre');
    }
  };

  function runDemo(name, btn) {
    resetDemo();
    var id = runId;
    demoActive = true;
    if (!tried) { tried = true; updateHint(); }
    if (btn) press(btn);
    if (modelBox.classList.contains('open')) openModelBox(false);
    setInput('');
    send.classList.remove('ready');
    setPh('reply');
    demoCaption.textContent = M.demo[name];
    DEMOS[name](id, btn).catch(function (err) { if (err !== CANCEL) throw err; });
  }

  tools.forEach(function (b, i) {
    b.addEventListener('click', function () { runDemo(b.dataset.tool, b); });
    function tip(on) {
      if (on) {
        toolTip.textContent = b.getAttribute('aria-label');
        toolTip.style.top = (toolbar.offsetTop + b.offsetTop + b.offsetHeight / 2) + 'px';
      }
      toolTip.classList.toggle('on', on);
      updateHint();
    }
    b.addEventListener('mouseenter', function () { tip(true); });
    b.addEventListener('mouseleave', function () { tip(false); });
    b.addEventListener('focus', function () { tip(true); });
    b.addEventListener('blur', function () { tip(false); });
    // Arrow keys move between tools (roving focus inside the toolbar).
    b.addEventListener('keydown', function (ev) {
      var d = ev.key === 'ArrowDown' ? 1 : ev.key === 'ArrowUp' ? -1 : 0;
      if (!d) return;
      ev.preventDefault();
      tools[(i + d + tools.length) % tools.length].focus();
    });
  });

  /* ---------- Go ---------- */

  refresh();
})();
