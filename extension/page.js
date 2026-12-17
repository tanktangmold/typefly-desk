// Typefly 屏幕向导：在网页里（扩展自己的隔离环境，网页的脚本碰不到）读出能看到的东西、按编号做事。
// 每个框架（iframe）各有一份。编号在这一页里不变（同一个元素一直是同一个号），页面换了重新编。
// 不读密码框里的字，不往密码框里填；不保存、不发出网页内容（只回给本机的向导）。
(() => {
  if (window.__typefly) return;

  const S = { map: new Map(), rev: new WeakMap(), next: 1 };
  const MAX_ITEMS = 500;
  const MAX_NAME = 120;

  const CLICKABLE = 'a[href],button,input:not([type=hidden]),select,textarea,summary,label[for],' +
    '[role=button],[role=link],[role=checkbox],[role=radio],[role=tab],[role=menuitem],[role=menuitemcheckbox],' +
    '[role=menuitemradio],[role=option],[role=switch],[role=combobox],[role=textbox],[role=searchbox],[role=slider],' +
    '[role=spinbutton],[role=treeitem],[contenteditable=""],[contenteditable=true],[onclick],[tabindex]:not([tabindex="-1"])';
  const TEXTY = 'h1,h2,h3,h4,h5,h6,p,li,td,th,dt,dd,label,figcaption,caption,legend,span,div,strong,b,em,small,time';

  function idOf(el) {
    let n = S.rev.get(el);
    if (!n) { n = S.next++; S.rev.set(el, n); }
    S.map.set(n, el);
    return n;
  }

  function visible(el, r) {
    if (r.width < 2 || r.height < 2) return false;
    const st = getComputedStyle(el);
    if (st.visibility === 'hidden' || st.visibility === 'collapse' || st.display === 'none' || Number(st.opacity) === 0) return false;
    return true;
  }

  function inView(r, margin) {
    return r.bottom > -margin && r.right > 0 && r.top < innerHeight + margin && r.left < innerWidth;
  }

  function clean(s) { return (s || '').replace(/\s+/g, ' ').trim(); }
  function cut(s, n) { s = clean(s); return s.length > n ? s.slice(0, n) + '…' : s; }

  function isPassword(el) {
    return el instanceof HTMLInputElement && (el.type === 'password' || /password|passcode|pin/i.test(el.autocomplete || ''));
  }

  function labelText(el) {
    const a = el.getAttribute('aria-label');
    if (a) return a;
    const by = el.getAttribute('aria-labelledby');
    if (by) {
      const t = by.split(/\s+/).map(id => document.getElementById(id)?.innerText || '').join(' ');
      if (clean(t)) return t;
    }
    if (el.id) {
      const l = document.querySelector('label[for="' + CSS.escape(el.id) + '"]');
      if (l && clean(l.innerText)) return l.innerText;
    }
    const wrap = el.closest('label');
    if (wrap && wrap !== el && clean(wrap.innerText)) return wrap.innerText;
    return '';
  }

  function nameOf(el) {
    const tag = el.tagName;
    let n = labelText(el);
    if (!clean(n) && (tag === 'INPUT' || tag === 'TEXTAREA')) n = el.placeholder || el.title || '';
    if (!clean(n) && (tag === 'INPUT') && /^(button|submit|reset)$/i.test(el.type)) n = el.value;
    if (!clean(n) && tag === 'IMG') n = el.alt || el.title || '';
    if (!clean(n)) n = el.innerText || el.textContent || '';
    if (!clean(n)) n = el.title || el.getAttribute('alt') || '';
    if (!clean(n)) {
      const img = el.querySelector('img[alt],svg[aria-label],[aria-label]');
      if (img) n = img.getAttribute('alt') || img.getAttribute('aria-label') || '';
    }
    // 只有图标、没有字的链接按钮：用它所在那一块的字来叫它（「东京店 营业中…」里的那个箭头）
    if (!clean(n)) {
      let p = el.parentElement;
      for (let i = 0; i < 4 && p && !clean(n); i++, p = p.parentElement) {
        const t = clean(p.innerText);
        if (t && t.length <= 300) n = '(icon in: ' + cut(t, 60) + ')';
      }
    }
    return cut(n, MAX_NAME);
  }

  function kindOf(el) {
    const tag = el.tagName, role = (el.getAttribute('role') || '').toLowerCase();
    const type = (el.type || '').toLowerCase();
    if (role === 'checkbox' || role === 'menuitemcheckbox' || (tag === 'INPUT' && type === 'checkbox')) return 'check box';
    if (role === 'switch') return 'switch';
    if (role === 'radio' || role === 'menuitemradio' || (tag === 'INPUT' && type === 'radio')) return 'radio button';
    if (tag === 'SELECT' || role === 'combobox' || role === 'listbox') return 'drop-down';
    if (tag === 'INPUT' && type === 'file') return 'file picker';
    if (tag === 'INPUT' && /^(button|submit|reset|image)$/.test(type)) return 'button';
    if (tag === 'INPUT' && /^(range)$/.test(type) || role === 'slider') return 'slider';
    if (tag === 'INPUT' && /^(date|datetime-local|month|week|time)$/.test(type)) return 'date field';
    if (tag === 'INPUT' || tag === 'TEXTAREA' || role === 'textbox' || role === 'searchbox' || role === 'spinbutton' || el.isContentEditable) return 'text box';
    if (tag === 'A' || role === 'link') return 'link';
    if (role === 'tab') return 'tab';
    if (role === 'menuitem') return 'menu item';
    if (role === 'option') return 'list item';
    if (role === 'treeitem') return 'tree item';
    if (tag === 'BUTTON' || role === 'button' || tag === 'SUMMARY') return 'button';
    if (tag === 'LABEL') return 'label';
    if (/^H[1-6]$/.test(tag)) return 'heading';
    if (tag === 'LI') return 'list item';
    if (tag === 'TD' || tag === 'TH') return 'cell';
    return 'clickable';
  }

  function stateOf(el, kind) {
    const s = [];
    if (el.disabled || el.getAttribute('aria-disabled') === 'true') s.push('disabled');
    const ac = el.getAttribute('aria-checked');
    if (el.checked === true || ac === 'true') s.push('on');
    else if (kind === 'check box' || kind === 'switch' || kind === 'radio button') s.push('off');
    if (el.getAttribute('aria-expanded') === 'true') s.push('expanded');
    if (el.getAttribute('aria-selected') === 'true' || el.selected) s.push('selected');
    if (el.required || el.getAttribute('aria-required') === 'true') s.push('required');
    if (el.readOnly) s.push('read-only');
    if (isPassword(el)) s.push('password');
    if (document.activeElement === el) s.push('focused');
    return s.join(', ');
  }

  function valueOf(el, kind) {
    if (isPassword(el)) return el.value ? '•••' : '';
    if (el.tagName === 'SELECT') {
      const o = el.selectedOptions?.[0];
      const opts = [...el.options].slice(0, 30).map(o => cut(o.text, 40)).join(' | ');
      return cut(o ? o.text : '', 60) + (opts ? '  (options: ' + opts + ')' : '');
    }
    if (kind === 'check box' || kind === 'radio button' || kind === 'switch') return '';
    if (kind === 'file picker') return el.files && el.files.length ? [...el.files].map(f => f.name).join(', ') : '';
    if (el.tagName === 'INPUT' || el.tagName === 'TEXTAREA') return cut(el.value, 200);
    if (el.isContentEditable) return cut(el.innerText, 200);
    return '';
  }

  // 有点击事件、但不是按钮链接的一块（cursor: pointer 的最外层）
  function pointerBlock(el) {
    const st = getComputedStyle(el);
    if (st.cursor !== 'pointer') return false;
    const p = el.parentElement;
    return !p || getComputedStyle(p).cursor !== 'pointer';
  }

  function ownText(el) {
    let t = '';
    for (const c of el.childNodes) if (c.nodeType === 3) t += c.nodeValue;
    return clean(t);
  }

  function snapshot(opts) {
    const margin = (opts && opts.margin) || 0;
    const items = [];
    const seen = new Set();
    const add = (el, kind, isControl) => {
      if (seen.has(el) || items.length >= MAX_ITEMS) return;
      const r = el.getBoundingClientRect();
      if (!visible(el, r) || !inView(r, margin)) return;
      seen.add(el);
      const name = kind === 'text' ? cut(el.innerText || ownText(el), 300) : nameOf(el);
      if (kind === 'text' && !name) return;
      items.push({
        n: idOf(el), kind, name, value: isControl ? valueOf(el, kind) : '', state: isControl ? stateOf(el, kind) : '',
        control: isControl, x: Math.round(r.left), y: Math.round(r.top), w: Math.round(r.width), h: Math.round(r.height),
      });
    };
    for (const el of document.querySelectorAll(CLICKABLE)) {
      // 有自己控件的 label：框本身已经用这段字当名字了，不重复列
      if (el.tagName === 'LABEL' && el.control) { seen.add(el); continue; }
      add(el, kindOf(el), true);
    }
    // 没有按钮链接角色、但能点的一块（很多网页的卡片、行）
    let checked = 0;
    for (const el of document.querySelectorAll('div,li,span,tr,td,article,section,img,svg')) {
      if (++checked > 4000) break;
      if (seen.has(el) || el.closest(CLICKABLE)) continue;
      const r = el.getBoundingClientRect();
      if (!inView(r, margin) || r.width < 8 || r.height < 8) continue;
      if (pointerBlock(el)) add(el, el.tagName === 'LI' ? 'list item' : 'clickable', true);
    }
    // 看得到的字（不在按钮链接里的）：标题、段落、表格格子、有自己文字的 span/div
    for (const el of document.querySelectorAll(TEXTY)) {
      if (items.length >= MAX_ITEMS) break;
      if (seen.has(el) || el.closest(CLICKABLE)) continue;
      const tag = el.tagName;
      const own = ownText(el);
      if ((tag === 'SPAN' || tag === 'DIV' || tag === 'STRONG' || tag === 'B' || tag === 'EM' || tag === 'SMALL' || tag === 'LI') && !own) continue;
      add(el, /^H[1-6]$/.test(tag) ? 'heading' : 'text', false);
    }
    const iframes = [...document.querySelectorAll('iframe,frame')].map(f => {
      const r = f.getBoundingClientRect();
      return { src: f.src || '', name: f.name || '', x: Math.round(r.left), y: Math.round(r.top), w: Math.round(r.width), h: Math.round(r.height) };
    });
    return {
      url: location.href, title: document.title, top: window === window.top,
      vp: { w: innerWidth, h: innerHeight, dpr: devicePixelRatio, sx: Math.round(scrollX), sy: Math.round(scrollY),
            dh: Math.round(document.documentElement.scrollHeight), dw: Math.round(document.documentElement.scrollWidth) },
      items, iframes, truncated: items.length >= MAX_ITEMS,
    };
  }

  function center(el) {
    const r = el.getBoundingClientRect();
    return { x: r.left + r.width / 2, y: r.top + r.height / 2 };
  }

  function fire(el, type, x, y, extra) {
    const opt = Object.assign({ bubbles: true, cancelable: true, composed: true, clientX: x, clientY: y, view: window, button: 0 }, extra || {});
    const E = type.startsWith('pointer') ? PointerEvent : MouseEvent;
    return el.dispatchEvent(new E(type, Object.assign(opt, type.startsWith('pointer') ? { pointerId: 1, pointerType: 'mouse', isPrimary: true } : {})));
  }

  function realClick(el) {
    const { x, y } = center(el);
    // 正中被别的东西挡着（浮层、透明遮罩）：点到最上面那一层——和真人点一样
    let hit = document.elementFromPoint(x, y);
    const target = hit && (el.contains(hit) || hit.contains(el)) ? hit : el;
    fire(target, 'pointerover', x, y); fire(target, 'pointerenter', x, y); fire(target, 'mouseover', x, y);
    fire(target, 'pointerdown', x, y, { buttons: 1 }); fire(target, 'mousedown', x, y, { buttons: 1 });
    if (target.focus) try { target.focus({ preventScroll: true }); } catch (_) {}
    fire(target, 'pointerup', x, y); fire(target, 'mouseup', x, y);
    // click()：链接、按钮、label、summary 的默认动作都会照常发生
    target.click();
    return target !== el ? 'click (top layer)' : 'click';
  }

  const INTERACTIVE = 'a[href],button,input,select,textarea,summary,[role=button],[role=link],[role=tab],[role=menuitem],[role=option],[role=checkbox],[role=radio],[role=switch]';

  // 一块地方（卡片、行）本身不是按钮链接：点里面真正能点的那个（和 Windows 版 0.7.1 一样的规则）
  function innerClickable(el) {
    if (el.matches(INTERACTIVE)) return null;
    const list = [...el.querySelectorAll('a[href],button,[role=button],[role=link]')].filter(k => {
      const r = k.getBoundingClientRect();
      return r.width > 1 && r.height > 1 && !k.disabled;
    });
    return list.find(k => k.matches('a[href],[role=link]')) || list[0] || null;
  }

  function nativeSet(el, value) {
    const proto = el instanceof HTMLTextAreaElement ? HTMLTextAreaElement.prototype : el instanceof HTMLSelectElement ? HTMLSelectElement.prototype : HTMLInputElement.prototype;
    const d = Object.getOwnPropertyDescriptor(proto, 'value');
    d.set.call(el, value);
    el.dispatchEvent(new Event('input', { bubbles: true, composed: true }));
    el.dispatchEvent(new Event('change', { bubbles: true, composed: true }));
  }

  function fill(el, value) {
    if (isPassword(el)) return { ok: false, why: 'password field: the user types it' };
    if (el.disabled || el.readOnly) return { ok: false, why: 'read-only' };
    el.scrollIntoView({ block: 'center', inline: 'nearest' });
    el.focus({ preventScroll: true });
    if (el.isContentEditable) {
      const sel = getSelection(); const range = document.createRange();
      range.selectNodeContents(el); sel.removeAllRanges(); sel.addRange(range);
      document.execCommand('insertText', false, value);
      return { ok: clean(el.innerText) === clean(value), how: 'insertText', now: cut(el.innerText, 200) };
    }
    if (el instanceof HTMLInputElement && /^(date|datetime-local|month|week|time|color|range|number)$/.test(el.type)) {
      value = normalizeFor(el.type, value);
      nativeSet(el, value);
      return { ok: el.value === value, how: 'set value', now: el.value };
    }
    // 像真人打字：选中原来的字，换成新的（网页框架都当成你打的）；不行再直接设值
    if (el.select) el.select();
    let ok = false;
    try { ok = document.execCommand('insertText', false, value) && el.value === value; } catch (_) {}
    if (!ok) nativeSet(el, value);
    return { ok: el.value === value, how: ok ? 'insertText' : 'set value', now: cut(el.value, 200) };
  }

  // 日期框只认 2027-02-10 这种写法：「2027年2月10日」「2027/2/10」都换过来；数字框去掉千分位
  function normalizeFor(type, v) {
    v = String(v).trim();
    const d = v.match(/(\d{4})\s*[-/.年]\s*(\d{1,2})\s*[-/.月]\s*(\d{1,2})/);
    const p2 = (x) => String(x).padStart(2, '0');
    if (type === 'date' && d) return `${d[1]}-${p2(d[2])}-${p2(d[3])}`;
    if (type === 'month') { const m = v.match(/(\d{4})\s*[-/.年]\s*(\d{1,2})/); if (m) return `${m[1]}-${p2(m[2])}`; }
    if (type === 'datetime-local' && d) { const t = v.match(/(\d{1,2})[:：](\d{2})/); return `${d[1]}-${p2(d[2])}-${p2(d[3])}T${t ? p2(t[1]) + ':' + t[2] : '00:00'}`; }
    if (type === 'time') { const t = v.match(/(\d{1,2})[:：](\d{2})/); if (t) return `${p2(t[1])}:${t[2]}`; }
    if (type === 'number' || type === 'range') return v.replace(/[,，\s]/g, '');
    return v;
  }

  function choose(el, value) {
    const want = clean(value).toLowerCase();
    if (el instanceof HTMLSelectElement) {
      const opts = [...el.options];
      const o = opts.find(o => clean(o.text).toLowerCase() === want) || opts.find(o => o.value.toLowerCase() === want) ||
                opts.find(o => clean(o.text).toLowerCase().includes(want));
      if (!o) return { ok: false, why: 'no such option', options: opts.slice(0, 30).map(o => clean(o.text)) };
      nativeSet(el, o.value);
      return { ok: el.value === o.value, how: 'select', now: clean(o.text) };
    }
    // 自己画的下拉框：先点开，下一步在弹出的选项里点
    realClick(el);
    return { ok: true, how: 'opened (pick the option next)', opened: true };
  }

  function setChecked(el, want) {
    const on = () => el.checked === true || el.getAttribute('aria-checked') === 'true';
    if (want === undefined || want === null || want === '' || (want === 'on') !== on()) realClick(el);
    return { ok: want === undefined || want === null || want === '' || (want === 'on') === on(), how: 'toggle', now: on() ? 'on' : 'off' };
  }

  function scrollBy(el, dir) {
    const dy = dir === 'up' ? -1 : dir === 'down' ? 1 : 0, dx = dir === 'left' ? -1 : dir === 'right' ? 1 : 0;
    // 往上找能滚的那一层；都不能就滚整页
    let box = el;
    while (box && box !== document.body && box !== document.documentElement) {
      const st = getComputedStyle(box);
      const can = (dy && /(auto|scroll)/.test(st.overflowY) && box.scrollHeight > box.clientHeight + 4) ||
                  (dx && /(auto|scroll)/.test(st.overflowX) && box.scrollWidth > box.clientWidth + 4);
      if (can) break;
      box = box.parentElement;
    }
    const page = !box || box === document.body || box === document.documentElement;
    const before = page ? [scrollX, scrollY] : [box.scrollLeft, box.scrollTop];
    const stepY = (page ? innerHeight : box.clientHeight) * 0.8 * dy, stepX = (page ? innerWidth : box.clientWidth) * 0.8 * dx;
    if (page) window.scrollBy({ left: stepX, top: stepY, behavior: 'instant' }); else box.scrollBy({ left: stepX, top: stepY, behavior: 'instant' });
    const after = page ? [scrollX, scrollY] : [box.scrollLeft, box.scrollTop];
    return { ok: true, moved: after[0] !== before[0] || after[1] !== before[1], how: page ? 'page' : 'inner box',
             at: Math.round(page ? (scrollY + innerHeight) / Math.max(1, document.documentElement.scrollHeight) * 100
                                 : (box.scrollTop + box.clientHeight) / Math.max(1, box.scrollHeight) * 100) };
  }

  function key(el, name) {
    const target = el || document.activeElement || document.body;
    const codes = { Enter: 13, Escape: 27, Tab: 9, ArrowDown: 40, ArrowUp: 38, Space: 32 };
    const k = name === 'Space' ? ' ' : name;
    const init = { key: k, code: name === 'Space' ? 'Space' : name, keyCode: codes[name] || 0, which: codes[name] || 0, bubbles: true, cancelable: true, composed: true };
    const go = target.dispatchEvent(new KeyboardEvent('keydown', init));
    target.dispatchEvent(new KeyboardEvent('keypress', init));
    target.dispatchEvent(new KeyboardEvent('keyup', init));
    // 回车在搜索框这类表单框里：和真人一样提交这个表单（网页自己拦下了就不提交）
    if (go && name === 'Enter' && target.form && target.tagName === 'INPUT') {
      if (target.form.requestSubmit) target.form.requestSubmit(); else target.form.submit();
      return { ok: true, how: 'enter (form)' };
    }
    return { ok: true, how: 'key ' + name };
  }

  function setFiles(el, files) {
    if (!(el instanceof HTMLInputElement) || el.type !== 'file') return { ok: false, why: 'not a file picker' };
    const dt = new DataTransfer();
    for (const f of files) {
      const bin = atob(f.data); const bytes = new Uint8Array(bin.length);
      for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
      dt.items.add(new File([bytes], f.name, { type: f.type || '' }));
      if (!el.multiple) break;
    }
    el.files = dt.files;
    el.dispatchEvent(new Event('input', { bubbles: true, composed: true }));
    el.dispatchEvent(new Event('change', { bubbles: true, composed: true }));
    return { ok: el.files.length > 0, how: 'files', now: [...el.files].map(f => f.name).join(', ') };
  }

  function act(n, action, value) {
    let el = n ? S.map.get(n) : null;
    if (n && (!el || !el.isConnected)) return { ok: false, why: 'gone' };
    // 指的是一个框的说明文字（label）：做在它的框上
    if (el && el.tagName === 'LABEL' && el.control && action !== 'read') el = el.control;
    if (el && action !== 'scroll' && action !== 'key') el.scrollIntoView({ block: 'center', inline: 'nearest' });
    switch (action) {
      case 'click': {
        // 「选择文件」框：点了会弹出系统的打开文件窗口（抢前台）：不点，用 files 把文件交给它
        if (el instanceof HTMLInputElement && el.type === 'file') return { ok: false, why: 'file picker: give the files instead of clicking' };
        const inner = innerClickable(el);
        if (inner) return { ok: true, how: realClick(inner) + ' (link inside)' };
        return { ok: true, how: realClick(el) };
      }
      case 'fill': return fill(el, String(value ?? ''));
      case 'select': return choose(el, String(value ?? ''));
      case 'check': return setChecked(el, value);
      case 'scroll': return scrollBy(el || document.scrollingElement || document.documentElement, value || 'down');
      case 'key': return key(el, value || 'Enter');
      case 'files': return setFiles(el, value || []);
      case 'focus': el.focus(); return { ok: document.activeElement === el, how: 'focus' };
      case 'read': return { ok: true, value: valueOf(el, kindOf(el)), state: stateOf(el, kindOf(el)), name: nameOf(el) };
      default: return { ok: false, why: 'unknown action ' + action };
    }
  }

  function text(limit) {
    const t = (document.body ? document.body.innerText : '') || '';
    return { url: location.href, title: document.title, top: window === window.top, text: t.length > limit ? t.slice(0, limit) + '…' : t, length: t.length };
  }

  // 页面安静下来（不再增删东西）以后再回话：最多等 timeout
  function quiet(ms, timeout) {
    return new Promise(resolve => {
      let last = Date.now();
      const obs = new MutationObserver(() => { last = Date.now(); });
      obs.observe(document, { subtree: true, childList: true, attributes: true, characterData: true });
      const start = Date.now();
      const tick = () => {
        const now = Date.now();
        if (document.readyState === 'complete' && now - last >= ms || now - start >= timeout) {
          obs.disconnect();
          resolve({ ok: true, waited: now - start, ready: document.readyState });
        } else setTimeout(tick, 100);
      };
      tick();
    });
  }

  window.__typefly = {
    run(cmd, a) {
      switch (cmd) {
        case 'snapshot': return snapshot(a);
        case 'act': return act(a.n, a.action, a.value);
        case 'text': return text(a.limit || 20000);
        case 'quiet': return quiet(a.ms || 500, a.timeout || 8000);
        default: return { ok: false, why: 'unknown ' + cmd };
      }
    },
  };
})();
