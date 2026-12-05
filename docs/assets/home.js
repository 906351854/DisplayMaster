/* ==========================================================================
   Display Master — 首页动效引擎
   --------------------------------------------------------------------------
   零依赖，所有动画都是「非线性」的：
     · 进出场用弹簧曲线（CSS 里的 --ease-*），位移用带阻尼的弹簧插值（下面 spring）
     · 滚动相关的东西（进度条、视差、导航）走同一个 rAF 循环 + 指数平滑，
       停下来就停表，不空转
   约定：
     · 页面没有脚本时，html 上不会有 .js，CSS 里那些「初始隐藏」都不生效，
       内容照样完整可读。
     · 系统开了「减少动效」（html.rm）就只做必要的状态更新，不做动画。
   ========================================================================== */

(function () {
  'use strict';

  var root = document.documentElement;
  var reduce = window.matchMedia &&
    window.matchMedia('(prefers-reduced-motion: reduce)').matches;
  if (reduce) root.classList.add('rm');

  /* 调试 / 截图用：地址后面加 ?still 直接看终态，不播进场动画 */
  if (/[?&]still\b/.test(location.search)) root.classList.add('still');

  /* 小工具 */
  function $(sel, ctx) { return (ctx || document).querySelector(sel); }
  function $$(sel, ctx) {
    return Array.prototype.slice.call((ctx || document).querySelectorAll(sel));
  }
  function clamp(v, a, b) { return Math.max(a, Math.min(b, v)); }

  /* ========================================================================
     1. 逐字拆分 + 渐变切片
     ======================================================================== */

  /* 把 [data-split] 里的文字拆成一粒粒 <span class="ch">，--i 是出场序号。
     渐变那一行（.grad）额外处理：整行的渐变被「切」到每个字上，
     这样每个字可以单独做位移/透明度动画，背景渐变仍然是连续的一条。 */
  function splitText() {
    $$('[data-split]').forEach(function (el) {
      var n = 0;

      (function walk(node) {
        Array.prototype.slice.call(node.childNodes).forEach(function (child) {
          if (child.nodeType === 3) {
            var text = child.nodeValue;
            if (!text.trim()) return;
            var frag = document.createDocumentFragment();
            for (var i = 0; i < text.length; i++) {
              var c = text[i];
              if (c === ' ' || c === '\u00a0') {
                frag.appendChild(document.createTextNode(' '));
                continue;
              }
              var s = document.createElement('span');
              s.className = 'ch';
              s.style.setProperty('--i', n++);
              s.textContent = c;
              frag.appendChild(s);
            }
            node.replaceChild(frag, child);
          } else if (child.nodeType === 1) {
            walk(child);
          }
        });
      })(el);

      /* 渐变切片：量出整行宽度 --lw 和每个字在行内的偏移 --x。
         .grad 是「行内一段」，data-split-grad 是「整个元素就是那一行」
         （顶部品牌大字用它）。两者量法一样，都要等字体到位再量一次。 */
      var lines = $$('.grad', el);
      if (el.hasAttribute('data-split-grad')) lines = [el];

      function measure() {
        lines.forEach(function (line) {
          var lw = line.offsetWidth;
          if (!lw) return;
          line.style.setProperty('--lw', lw + 'px');
          $$('.ch', line).forEach(function (ch) {
            ch.style.setProperty('--x', ch.offsetLeft + 'px');
          });
        });
      }

      measure();
      /* 字体晚到（本地字体、慢网）会让首量偏小，量错一次色带就断成两截 */
      if (document.fonts && document.fonts.ready) {
        document.fonts.ready.then(measure);
      }
    });
  }

  /* ========================================================================
     2. 滚动进场
     ======================================================================== */

  function initReveal() {
    var items = $$('[data-reveal], [data-split]');
    if (!items.length) return;

    if (reduce || !('IntersectionObserver' in window)) {
      items.forEach(function (el) { el.classList.add('in'); });
      return;
    }

    function show(el) { el.classList.add('in'); }

    /* 手动判一次「在不在视口里」。观察器在离屏渲染、后台标签页这类场合
       可能一次都不回调，或者回调了但全部报「不相交」，所以不能只靠它。 */
    function sweep() {
      var vh = window.innerHeight || 800;
      items.forEach(function (el) {
        if (el.classList.contains('in')) return;
        var r = el.getBoundingClientRect();
        if (r.top < vh * 0.94 && r.bottom > 0) show(el);
      });
    }

    var io = new IntersectionObserver(function (entries) {
      entries.forEach(function (e) {
        if (!e.isIntersecting) return;
        show(e.target);
        io.unobserve(e.target);
      });
    }, { threshold: 0.12, rootMargin: '0px 0px -6% 0px' });

    items.forEach(function (el) { io.observe(el); });

    var ticking = false;
    function onScroll() {
      if (ticking) return;
      ticking = true;
      requestAnimationFrame(function () { ticking = false; sweep(); });
    }

    window.addEventListener('scroll', onScroll, { passive: true });
    window.addEventListener('resize', onScroll);
    window.addEventListener('load', sweep);
    sweep();
    window.setTimeout(sweep, 400);

    /* 兜底：以上都走完还是一条都没亮（页面压根没进入过渲染循环），
       就直接把终态亮出来，不能让整页停在一片空白上。正常浏览器里不会走到这里。 */
    window.setTimeout(function () {
      if (items.some(function (el) { return el.classList.contains('in'); })) return;
      root.classList.add('still');
      items.forEach(show);
    }, 1600);
  }

  /* ========================================================================
     3. 滚动引擎：进度条 / 导航 / 视差
     ======================================================================== */

  function initScroll() {
    var nav = $('.nav');
    var parallax = $$('[data-parallax]');
    var cur = window.scrollY || 0;
    var raf = 0;

    function apply(y) {
      var max = Math.max(1, document.documentElement.scrollHeight - window.innerHeight);
      root.style.setProperty('--p', clamp(y / max, 0, 1).toFixed(4));

      if (nav) nav.classList.toggle('scrolled', y > 24);

      /* 视差：按「元素中心离视口中心多远」算位移，系数可正可负 */
      var vh = window.innerHeight;
      parallax.forEach(function (el) {
        var k = parseFloat(el.getAttribute('data-parallax')) || 0;
        var rect = el.getBoundingClientRect();
        var mid = rect.top + rect.height / 2 - vh / 2;
        el.style.transform = 'translate3d(0,' + (mid * k).toFixed(2) + 'px,0)';
      });
    }

    function frame() {
      var target = window.scrollY || 0;
      var d = target - cur;
      if (Math.abs(d) < 0.4) {
        cur = target;
        apply(cur);
        raf = 0;
        return;
      }
      cur += d * 0.18;                 // 指数平滑：滚轮停手后还会再滑一小段
      apply(cur);
      raf = requestAnimationFrame(frame);
    }

    function kick() { if (!raf) raf = requestAnimationFrame(frame); }

    window.addEventListener('scroll', kick, { passive: true });
    window.addEventListener('resize', kick);
    apply(cur);
  }

  /* ========================================================================
     4. 磁吸按钮 + 图标 3D 倾斜
     ======================================================================== */

  function initMagnetic() {
    if (reduce) return;
    $$('[data-magnetic]').forEach(function (el) {
      el.addEventListener('pointermove', function (e) {
        var r = el.getBoundingClientRect();
        var dx = (e.clientX - (r.left + r.width / 2)) / (r.width / 2);
        var dy = (e.clientY - (r.top + r.height / 2)) / (r.height / 2);
        el.style.setProperty('--mx', (dx * 7).toFixed(2) + 'px');
        el.style.setProperty('--my', (dy * 5).toFixed(2) + 'px');
      });
      el.addEventListener('pointerleave', function () {
        el.style.setProperty('--mx', '0px');
        el.style.setProperty('--my', '0px');
      });
    });
  }

  /* 图标跟着鼠标倾斜：目标角度 + 指数平滑，不跟着刷新率硬转 */
  function initOrbTilt() {
    var orb = $('.hero-orb');
    if (!orb || reduce) return;

    var icon = $('.hero-icon', orb);
    if (!icon) return;

    var tx = 0, ty = 0, cx = 0, cy = 0, raf = 0;

    function frame() {
      cx += (tx - cx) * 0.12;
      cy += (ty - cy) * 0.12;
      icon.style.transform =
        'perspective(700px) rotateX(' + cy.toFixed(2) + 'deg) rotateY(' + cx.toFixed(2) + 'deg)';
      if (Math.abs(tx - cx) > 0.05 || Math.abs(ty - cy) > 0.05) {
        raf = requestAnimationFrame(frame);
      } else {
        raf = 0;
      }
    }

    window.addEventListener('pointermove', function (e) {
      var r = orb.getBoundingClientRect();
      var dx = clamp((e.clientX - (r.left + r.width / 2)) / (window.innerWidth * 0.5), -1, 1);
      var dy = clamp((e.clientY - (r.top + r.height / 2)) / (window.innerHeight * 0.5), -1, 1);
      tx = dx * 16;
      ty = -dy * 14;
      if (!raf) raf = requestAnimationFrame(frame);
    }, { passive: true });

    window.addEventListener('pointerleave', function () {
      tx = 0; ty = 0;
      if (!raf) raf = requestAnimationFrame(frame);
    });
  }

  /* ========================================================================
     5. 卡片聚光（鼠标位置写进 --mx / --my）
     ======================================================================== */

  function initSpotlight() {
    $$('.bento-card, .doc-card').forEach(function (card) {
      card.addEventListener('pointermove', function (e) {
        var r = card.getBoundingClientRect();
        card.style.setProperty('--mx', (e.clientX - r.left).toFixed(1) + 'px');
        card.style.setProperty('--my', (e.clientY - r.top).toFixed(1) + 'px');
      });
    });
  }

  /* ========================================================================
     6. 菜单示意图的自动演示
     ----------------------------------------------------------------------
     只演示「亮度条」：滑块位置和右边的百分比一起变，才不会自相矛盾。
     （开关、分辨率那几项一动就要连带改文字，这里不去碰。）
     进入视口才跑，离开就停 —— 不在眼前的时候不空转。
     ======================================================================== */

  function initMockDemo() {
    var stage = $('.mock-stage');
    if (!stage || reduce) return;

    var card = $('.mock-card:nth-child(1)', stage);
    var track = card && $('.mock-track:not(.dots)', card);
    var val = card && $('.mock-ctrl .val', card);
    if (!track || !val) return;

    var steps = [1, 0.46, 0.86];      // 依次停在这三个档位
    var idx = 0;
    var cur = 1, vel = 0;
    var raf = 0, timer = 0, visible = false;

    function frame() {
      var d = steps[idx] - cur;
      vel = (vel + d * 0.085) * 0.8;  // 阻尼弹簧：拖到头会稍微过冲一点再回来
      cur += vel;
      track.style.setProperty('--t', clamp(cur, 0, 1).toFixed(3));
      val.textContent = Math.round(clamp(cur, 0, 1) * 100) + '%';
      raf = requestAnimationFrame(frame);
    }

    function play() {
      if (raf) return;
      raf = requestAnimationFrame(frame);
      timer = window.setInterval(function () {
        idx = (idx + 1) % steps.length;
      }, 2300);
    }

    function stop() {
      if (raf) { cancelAnimationFrame(raf); raf = 0; }
      window.clearInterval(timer);
      timer = 0;
    }

    if (!('IntersectionObserver' in window)) return;
    new IntersectionObserver(function (entries) {
      entries.forEach(function (e) {
        visible = e.isIntersecting;
        stage.classList.toggle('playing', visible);
        if (visible) play(); else stop();
      });
    }, { threshold: 0.25 }).observe(stage);

    document.addEventListener('visibilitychange', function () {
      if (document.hidden) stop();
      else if (visible) play();
    });
  }

  /* ========================================================================
     7. 屏幕圆角实验室
     ----------------------------------------------------------------------
     曲线：超椭圆 |x|^n + |y|^n = r^n，n = 2 就是普通圆弧。
       · n = 2   圆弧 —— 切点处曲率从 0 直接跳到 1/r，所以看起来有「折」
       · n = 3   平滑 —— 曲率连续降到 0
       · n = 4.5 连续曲率 —— 更接近 MacBook / 灵动岛那种转角
     这里用和 app 里同一个公式画出来，参数也用弹簧插值过渡。
     ======================================================================== */

  var SHAPES = {
    arc:    { n: 2.0, label: '圆弧' },
    smooth: { n: 3.0, label: '平滑' },
    g2:     { n: 4.5, label: '连续曲率' }
  };

  /* 一个角的采样点：[a, b] = [离竖边的距离, 离横边的距离]，
     t 从 0（落在竖边上）走到 π/2（落在横边上） */
  function corner(r, n, steps) {
    var pts = [];
    for (var i = 0; i <= steps; i++) {
      var t = (i / steps) * Math.PI / 2;
      pts.push([
        r - r * Math.pow(Math.cos(t), 2 / n),
        r - r * Math.pow(Math.sin(t), 2 / n)
      ]);
    }
    return pts;
  }

  function num(v) { return Math.round(v * 100) / 100; }

  /* 整块屏的轮廓（顺时针） */
  function screenPath(x, y, w, h, r, n) {
    r = clamp(r, 0, Math.min(w, h) / 2);
    if (r < 0.4) {
      return 'M' + x + ',' + y + 'h' + w + 'v' + h + 'h' + (-w) + 'z';
    }
    var c = corner(r, n, 26);
    var d = 'M' + num(x + r) + ',' + num(y);

    d += 'L' + num(x + w - r) + ',' + num(y);
    for (var i = c.length - 1; i >= 0; i--) d += 'L' + num(x + w - c[i][0]) + ',' + num(y + c[i][1]);
    d += 'L' + num(x + w) + ',' + num(y + h - r);
    for (i = 0; i < c.length; i++) d += 'L' + num(x + w - c[i][0]) + ',' + num(y + h - c[i][1]);
    d += 'L' + num(x + r) + ',' + num(y + h);
    for (i = c.length - 1; i >= 0; i--) d += 'L' + num(x + c[i][0]) + ',' + num(y + h - c[i][1]);
    d += 'L' + num(x) + ',' + num(y + r);
    for (i = 0; i < c.length; i++) d += 'L' + num(x + c[i][0]) + ',' + num(y + c[i][1]);
    return d + 'z';
  }

  /* 单个角的曲线（左上角，放大镜里用） */
  function cornerPath(ox, oy, r, n) {
    var c = corner(r, n, 40);
    var d = '';
    for (var i = 0; i < c.length; i++) {
      d += (i ? 'L' : 'M') + num(ox + c[i][0]) + ',' + num(oy + c[i][1]);
    }
    return d;
  }

  /* 曲率随弧长的变化（已乘 r 归一化：圆弧恒为 1）。
     用三点外接圆算曲率，数值上比求二阶导稳。 */
  function curvature(r, n, steps) {
    var c = corner(r, n, steps);
    var len = [0];
    for (var i = 1; i < c.length; i++) {
      len.push(len[i - 1] + Math.hypot(c[i][0] - c[i - 1][0], c[i][1] - c[i - 1][1]));
    }
    var total = len[len.length - 1] || 1;
    var out = [];
    for (i = 1; i < c.length - 1; i++) {
      var ax = c[i - 1][0], ay = c[i - 1][1];
      var bx = c[i][0], by = c[i][1];
      var cx = c[i + 1][0], cy = c[i + 1][1];
      var area2 = Math.abs((bx - ax) * (cy - ay) - (cx - ax) * (by - ay));
      var d1 = Math.hypot(bx - ax, by - ay);
      var d2 = Math.hypot(cx - bx, cy - by);
      var d3 = Math.hypot(cx - ax, cy - ay);
      var k = d1 * d2 * d3 > 1e-9 ? (2 * area2) / (d1 * d2 * d3) : 0;
      out.push([len[i] / total, k * r]);
    }
    return out;
  }

  function initCornerLab() {
    var lab = $('.corner-lab');
    if (!lab) return;

    var pathEl = $('.corner-screen-shape', lab);
    var bezelEl = $('.corner-screen .bezel', lab);
    var zoomLive = $('.curve--live', lab);
    var zoomFill = $('.zoom-fill', lab);
    var kLive = $('.k-live', lab);
    var kArc = $('.k-arc', lab);
    var rangeEl = $('.range', lab);
    var rangeOut = $('[data-corner-out]', lab);
    var seg = $('.seg', lab);
    var toggle = $('.switch', lab);
    var nOut = $('[data-corner-n]', lab);

    /* 屏幕在 viewBox 里的位置 */
    var SX = 30, SY = 30, SW = 1540, SH = 940;

    /* 曲率曲线：两端各补一小段直边（曲率 0），这样圆弧那条的「台阶」才看得见 */
    function kPath(n) {
      var series = curvature(200, n, 60);
      var x0 = 24, x1 = 276, y0 = 104, y1 = 22;
      var d = 'M' + x0 + ',' + y0 + 'L' + (x0 + 14) + ',' + y0;
      for (var i = 0; i < series.length; i++) {
        var px = x0 + 14 + (x1 - x0 - 28) * series[i][0];
        var py = y0 + (y1 - y0) * clamp(series[i][1] / 3.0, 0, 1);
        d += 'L' + num(px) + ',' + num(py);
      }
      return d + 'L' + (x1 - 14) + ',' + y0 + 'L' + x1 + ',' + y0;
    }

    var cur = { r: 78, n: 3, on: 1 };
    var target = { r: 78, n: 3, on: 1 };
    var vel = { r: 0, n: 0, on: 0 };
    var raf = 0;
    var lastR = 78;

    function draw() {
      var r = cur.r * cur.on;
      var n = Math.max(2, cur.n);

      if (pathEl) pathEl.setAttribute('d', screenPath(SX, SY, SW, SH, r, n));
      if (bezelEl) bezelEl.setAttribute('d', screenPath(SX, SY, SW, SH, r, n));
      if (zoomLive) zoomLive.setAttribute('d', cornerPath(40, 40, 200, n));
      /* 放大镜里「屏」的那一块：曲线 + 往右下补满 */
      if (zoomFill) zoomFill.setAttribute('d', cornerPath(40, 40, 200, n) + 'L300,40L300,300L40,300Z');
      if (kLive) kLive.setAttribute('d', kPath(n));

      if (nOut) nOut.textContent = 'n = ' + n.toFixed(1);
      if (rangeOut) rangeOut.textContent = (r / SW * 100).toFixed(1) + '% 屏宽';
    }

    function frame() {
      var moving = false;
      ['r', 'n', 'on'].forEach(function (k) {
        var d = target[k] - cur[k];
        if (Math.abs(d) < 0.002 && Math.abs(vel[k]) < 0.002) {
          cur[k] = target[k];
          vel[k] = 0;
          return;
        }
        /* 半隐式欧拉弹簧：带一点过冲，参数切换时能看出「弹」了一下 */
        vel[k] = (vel[k] + d * 0.11) * 0.74;
        cur[k] += vel[k];
        moving = true;
      });
      cur.r = Math.max(0, cur.r);
      cur.n = Math.max(2, cur.n);
      draw();
      raf = moving ? requestAnimationFrame(frame) : 0;
    }

    function kick() {
      if (reduce) {
        cur.r = target.r; cur.n = target.n; cur.on = target.on;
        draw();
        return;
      }
      if (!raf) raf = requestAnimationFrame(frame);
    }

    /* —— 圆角大小 —— */
    if (rangeEl) {
      rangeEl.addEventListener('input', function () {
        target.r = parseFloat(rangeEl.value);
        lastR = target.r;
        kick();
      });
    }

    /* —— 三档形状：选中胶囊滑过去 —— */
    function movePill() {
      if (!seg) return;
      var btn = $('button[aria-checked="true"]', seg);
      var pill = $('.seg-pill', seg);
      if (!btn || !pill) return;
      pill.style.setProperty('--x', btn.offsetLeft - 3 + 'px');
      pill.style.setProperty('--w', btn.offsetWidth + 'px');
    }

    if (seg) {
      $$('button', seg).forEach(function (btn) {
        btn.addEventListener('click', function () {
          $$('button', seg).forEach(function (b) {
            b.setAttribute('aria-checked', b === btn ? 'true' : 'false');
          });
          var key = btn.getAttribute('data-shape');
          if (SHAPES[key]) target.n = SHAPES[key].n;
          movePill();
          kick();
        });
      });
      window.addEventListener('resize', movePill);
      movePill();
    }

    /* —— 总开关：关掉时半径弹回 0 —— */
    if (toggle) {
      toggle.addEventListener('click', function () {
        var on = toggle.getAttribute('aria-pressed') !== 'true';
        toggle.setAttribute('aria-pressed', on ? 'true' : 'false');
        target.on = on ? 1 : 0;
        if (on && target.r < 8) { target.r = lastR || 78; if (rangeEl) rangeEl.value = target.r; }
        kick();
      });
    }

    draw();
    if (kArc) kArc.setAttribute('d', kPath(2));   // 参照线：普通圆弧的曲率台阶
    /* 放大镜里另外两档的虚线参照：圆弧 / 平滑 / 连续曲率 */
    $$('.curve--arc', lab).forEach(function (el) { el.setAttribute('d', cornerPath(40, 40, 200, 2)); });
    $$('.curve--smooth', lab).forEach(function (el) { el.setAttribute('d', cornerPath(40, 40, 200, 3)); });
    $$('.curve--g2', lab).forEach(function (el) { el.setAttribute('d', cornerPath(40, 40, 200, 4.5)); });
    /* 首次进入时从 0 弹出来，比一上来就画好更有戏 */
    if (!reduce) {
      cur.r = 0; cur.on = 1;
      target.r = parseFloat(rangeEl ? rangeEl.value : 78);
      kick();
    }
  }

  /* ========================================================================
     8. 版本更新：折叠动画
     ----------------------------------------------------------------------
     <details> 本身不能做高度过渡，所以由这里接管：点 summary 时先拦住默认行为，
     靠 .is-open 驱动 grid-template-rows 从 0fr 展开，动画结束再补上 / 摘掉 open。
     脚本没跑起来时 details 照常工作（原生折叠）。
     ======================================================================== */

  function initChangelog() {
    var items = $$('.cl-item');
    if (!items.length) return;

    /* ---- 整栏折叠：默认只留最近几条，其余收在按钮后面 ----
       二十多个版本全摊开的话，这一栏比正文还长。条目由 gen-changelog.py
       生成，所以折叠壳和按钮都在运行时加，不去动生成器的输出。 */
    var FOLD = 3;
    var box = items[0].parentNode;
    if (box && items.length > FOLD) {
      box.classList.add('is-folded');

      var more = document.createElement('button');
      more.type = 'button';
      more.className = 'cl-more';
      more.setAttribute('aria-expanded', 'false');
      more.innerHTML =
        '<span class="cl-more-label"></span>' +
        '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" ' +
        'stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">' +
        '<path d="M6 9l6 6 6-6"/></svg>';
      items[items.length - 1].parentNode.insertBefore(more, null);

      var label = $('.cl-more-label', more);
      function setLabel(open) {
        label.textContent = open
          ? '收起'
          : '展开全部 ' + items.length + ' 个版本';
      }
      setLabel(false);

      /* 展开时逐条错峰入场：--n 是它在「被藏起来的那批」里的序号 */
      items.forEach(function (it, i) {
        if (i >= FOLD) it.style.setProperty('--n', i - FOLD);
      });

      more.addEventListener('click', function () {
        var open = !box.classList.contains('is-folded');
        if (open) {
          box.classList.add('is-folded');
          box.classList.remove('is-unfolding');
        } else {
          box.classList.remove('is-folded');
          box.classList.add('is-unfolding');
        }
        more.setAttribute('aria-expanded', String(!open));
        setLabel(!open);
      });
    }

    items.forEach(function (item) {
      var body = $('.cl-body', item);
      var summary = $('summary', item);
      if (!body || !summary) return;

      /* 动画需要一个单独的内层容器来裁剪 */
      if (!$('.cl-body-inner', body)) {
        var inner = document.createElement('div');
        inner.className = 'cl-body-inner';
        while (body.firstChild) inner.appendChild(body.firstChild);
        body.appendChild(inner);
      }

      if (item.hasAttribute('open')) {
        item.classList.add('is-open');
        /* 首屏就展开的那一条不要播入场动画：先关掉过渡，等布局稳定再放开 */
        body.style.transition = 'none';
        requestAnimationFrame(function () {
          requestAnimationFrame(function () { body.style.transition = ''; });
        });
      } else {
        item.classList.remove('is-open');
      }

      if (reduce) return;   // 减少动效：交回原生行为

      summary.addEventListener('click', function (e) {
        e.preventDefault();
        var opening = !item.classList.contains('is-open');

        if (opening) {
          item.setAttribute('open', '');
          /* 先让 open 生效、量出高度，再加类触发过渡 */
          requestAnimationFrame(function () {
            requestAnimationFrame(function () { item.classList.add('is-open'); });
          });
        } else {
          item.classList.remove('is-open');
          window.setTimeout(function () {
            if (!item.classList.contains('is-open')) item.removeAttribute('open');
          }, 560);
        }
      });
    });
  }

  /* ========================================================================
     启动
     ======================================================================== */

  function boot() {
    /* 页面到底有没有在出帧？离屏渲染、打印、被系统冻结的标签页里 rAF 一次都不会回调，
       而 CSS 过渡和关键帧也都不会推进 —— 这时所有「进场动画」会永远停在起点，
       整页看起来就是一片空白。探测到这种场合就直接切到终态。 */
    var rafFired = false;
    requestAnimationFrame(function () { rafFired = true; });
    window.setTimeout(function () {
      if (!rafFired && !root.classList.contains('still')) root.classList.add('still');
    }, 1200);

    splitText();
    initReveal();
    initScroll();
    initMagnetic();
    initOrbTilt();
    initSpotlight();
    initMockDemo();
    initCornerLab();
    initChangelog();
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', boot);
  } else {
    boot();
  }
})();
