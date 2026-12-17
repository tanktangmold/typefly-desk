// Typefly 屏幕向导的浏览器扩展（测试版）：只和这台电脑上的向导说话（ws://127.0.0.1），不连任何外面的服务器。
// 向导发来 {id, cmd, args}，这里回 {id, ok, result | error}。网页内容只回给向导，不保存、不写日志。
const PORT = 47831;
const VERSION = chrome.runtime.getManifest().version;
let ws = null;
let connecting = false;

function connect() {
  if (connecting || (ws && (ws.readyState === WebSocket.OPEN || ws.readyState === WebSocket.CONNECTING))) return;
  connecting = true;
  let sock;
  try { sock = new WebSocket(`ws://127.0.0.1:${PORT}/typefly-guide`); }
  catch (_) { connecting = false; return; }
  ws = sock;
  sock.onopen = () => {
    connecting = false;
    showState(true);
    send({ hello: 'typefly-bridge', version: VERSION, ua: navigator.userAgent });
  };
  sock.onmessage = async ev => {
    let msg;
    try { msg = JSON.parse(ev.data); } catch (_) { return; }
    if (msg.ping) { send({ pong: msg.ping }); return; }
    if (msg.id == null) return;
    try {
      // 一件事最多做 25 秒（页面卡住时也要回话，别让向导干等）
      const result = await Promise.race([handle(msg.cmd, msg.args || {}),
        new Promise((_, no) => setTimeout(() => no(new Error('timeout in extension')), Math.min(25000, (msg.args && msg.args.timeout || 0) + 20000)))]);
      send({ id: msg.id, ok: true, result });
    } catch (e) {
      send({ id: msg.id, ok: false, error: String(e && e.message || e) });
    }
  };
  sock.onclose = () => { connecting = false; if (ws === sock) { ws = null; showState(false); } setTimeout(connect, 1500); };
  sock.onerror = () => { connecting = false; };
}

// 扩展图标上显示连没连上（绿色「OK」= 连上了屏幕向导）
function showState(up) {
  try {
    chrome.action.setBadgeText({ text: up ? 'OK' : '' });
    chrome.action.setBadgeBackgroundColor({ color: '#1a7f37' });
    chrome.action.setTitle({ title: up ? 'Typefly 屏幕向导：已连上' : 'Typefly 屏幕向导：还没连上（向导没在运行？）' });
  } catch (_) {}
}

function send(obj) {
  if (ws && ws.readyState === WebSocket.OPEN) ws.send(JSON.stringify(obj));
}

// 向导没开的时候扩展会睡着：每 30 秒醒一下看看向导在不在
chrome.alarms.create('typefly-reconnect', { periodInMinutes: 0.5 });
chrome.alarms.onAlarm.addListener(() => connect());
chrome.runtime.onStartup.addListener(connect);
chrome.runtime.onInstalled.addListener(connect);
connect();

async function inject(tabId, frameIds) {
  const target = frameIds ? { tabId, frameIds } : { tabId, allFrames: true };
  // injectImmediately：页面还在加载（广告、图片没完）也马上读，不等它全部加载完
  await chrome.scripting.executeScript({ target, files: ['page.js'], injectImmediately: true });
}

async function run(tabId, frameIds, cmd, args) {
  await inject(tabId, frameIds);
  const target = frameIds ? { tabId, frameIds } : { tabId, allFrames: true };
  const res = await chrome.scripting.executeScript({ target, func: (c, a) => window.__typefly.run(c, a), args: [cmd, args], injectImmediately: true });
  return res.map(r => ({ frameId: r.frameId, result: r.result, error: r.error && String(r.error) }));
}

function waitComplete(tabId, timeout) {
  return new Promise(resolve => {
    const start = Date.now();
    const tick = async () => {
      let t;
      try { t = await chrome.tabs.get(tabId); } catch (_) { resolve({ gone: true }); return; }
      if (t.status === 'complete' || Date.now() - start > timeout) resolve({ status: t.status, waited: Date.now() - start });
      else setTimeout(tick, 150);
    };
    tick();
  });
}

// 每个框架在整个网页里的位置（iframe 里的东西要加上 iframe 的位置）
async function frameOffsets(tabId, frames) {
  const nav = await chrome.webNavigation.getAllFrames({ tabId }) || [];
  const parentOf = new Map(nav.map(f => [f.frameId, f.parentFrameId]));
  const urlOf = new Map(nav.map(f => [f.frameId, f.url]));
  const byId = new Map(frames.map(f => [f.frameId, f.result]));
  const used = new Map();   // parent frameId → iframes already matched
  const off = new Map([[0, { x: 0, y: 0 }]]);
  const resolve = (id, depth) => {
    if (off.has(id)) return off.get(id);
    if (depth > 8) return null;
    const p = parentOf.get(id);
    const pr = byId.get(p);
    const po = p == null || p < 0 ? null : resolve(p, depth + 1);
    if (!pr || !po) return null;
    const taken = used.get(p) || new Set();
    const url = urlOf.get(id) || '';
    let idx = pr.iframes.findIndex((f, i) => !taken.has(i) && f.src && (url === f.src || url.startsWith(f.src) || f.src.startsWith(url)));
    if (idx < 0) idx = pr.iframes.findIndex((f, i) => !taken.has(i));
    if (idx < 0) return null;
    taken.add(idx); used.set(p, taken);
    const fr = pr.iframes[idx];
    const o = { x: po.x + fr.x, y: po.y + fr.y, clip: { x: po.x + fr.x, y: po.y + fr.y, w: fr.w, h: fr.h } };
    off.set(id, o);
    return o;
  };
  for (const f of frames) resolve(f.frameId, 0);
  return off;
}

async function handle(cmd, a) {
  switch (cmd) {
    case 'tabs': {
      const tabs = await chrome.tabs.query({});
      return tabs.map(t => ({ id: t.id, windowId: t.windowId, active: t.active, url: t.url, title: t.title, status: t.status }));
    }
    case 'open': {
      // 在向导自己的窗口里开（不抢你正在用的窗口）；给了 tabId 就在那个标签页里换网址
      let tab;
      if (a.tabId) tab = await chrome.tabs.update(a.tabId, { url: a.url });
      else if (a.windowId) tab = await chrome.tabs.create({ windowId: a.windowId, url: a.url, active: true });
      else if (a.nearTab) { const near = await chrome.tabs.get(a.nearTab); tab = await chrome.tabs.create({ windowId: near.windowId, url: a.url, active: true, index: near.index + 1 }); }
      else {
        const w = await chrome.windows.create({ url: a.url, focused: false, state: 'normal', width: a.width || 1280, height: a.height || 900, left: a.left, top: a.top });
        tab = w.tabs[0];
      }
      const done = await waitComplete(tab.id, a.timeout || 15000);
      return { tabId: tab.id, windowId: tab.windowId, ...done };
    }
    case 'activate': {
      const t = await chrome.tabs.update(a.tabId, { active: true });
      return { tabId: t.id, windowId: t.windowId };
    }
    case 'close': {
      await chrome.tabs.remove(a.tabId);
      return { closed: true };
    }
    case 'wait': {
      const done = await waitComplete(a.tabId, a.timeout || 15000);
      if (done.gone) return done;
      const q = await run(a.tabId, [0], 'quiet', { ms: a.ms || 500, timeout: a.quietTimeout || 6000 });
      const t = await chrome.tabs.get(a.tabId);
      return { ...done, quiet: q[0] && q[0].result, url: t.url, title: t.title };
    }
    case 'snapshot': {
      const frames = (await run(a.tabId, null, 'snapshot', { margin: a.margin || 0 })).filter(f => f.result);
      const off = await frameOffsets(a.tabId, frames);
      const t = await chrome.tabs.get(a.tabId);
      const out = [];
      let main = null;
      for (const f of frames) {
        const r = f.result;
        if (f.frameId === 0) main = r;
        const o = off.get(f.frameId);
        if (!o) continue;   // 找不到放在哪儿的框架（藏起来的、太小的）
        for (const it of r.items) {
          const x = it.x + o.x, y = it.y + o.y;
          // iframe 里只要在 iframe 看得到的范围里的
          if (o.clip && (x + it.w < o.clip.x || y + it.h < o.clip.y || x > o.clip.x + o.clip.w || y > o.clip.y + o.clip.h)) continue;
          out.push({ ...it, x, y, frameId: f.frameId });
        }
      }
      return { url: t.url, title: t.title, status: t.status, vp: main && main.vp, frames: frames.length, truncated: frames.some(f => f.result.truncated), items: out };
    }
    case 'act': {
      const r = await run(a.tabId, [a.frameId || 0], 'act', { n: a.n, action: a.action, value: a.value });
      return r[0] ? (r[0].result || { ok: false, why: r[0].error || 'no result' }) : { ok: false, why: 'no frame' };
    }
    case 'text': {
      const r = await run(a.tabId, null, 'text', { limit: a.limit || 20000 });
      return r.filter(x => x.result).map(x => ({ frameId: x.frameId, ...x.result }));
    }
    case 'capture': {
      const t = await chrome.tabs.get(a.tabId);
      const data = await chrome.tabs.captureVisibleTab(t.windowId, { format: 'jpeg', quality: a.quality || 70 });
      return { data };
    }
    default:
      throw new Error('unknown command ' + cmd);
  }
}
