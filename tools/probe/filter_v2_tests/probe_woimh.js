/** woimh 恢复验证：详情→章节→逐章尝试页图（跳过无图番外/付费章） */
const fs = require('fs');
const path = require('path');
const http = require('http');
const https = require('https');
const { DOMParser } = require('linkedom');
globalThis.DOMParser = DOMParser;

const RUNTIME = 'E:/HW/Mohen/entry/src/main/resources/rawfile/plugin/runtime.html';
const PLUGINS_DIR = 'E:/HW/Mohen/plugins-dist';
const REQ_TIMEOUT = 20000;

function httpText(url, method, body, headers, depth) {
  const d = depth || 0;
  return new Promise((resolve, reject) => {
    if (d > 5) { reject(new Error('too many redirects')); return; }
    const u = new URL(url);
    const lib = u.protocol === 'http:' ? http : https;
    const isHttp = lib === http;
    const req = lib.request({
      hostname: u.hostname,
      port: u.port || (isHttp ? 80 : 443),
      path: u.pathname + u.search,
      method: method,
      headers: Object.assign({}, headers, { Host: u.hostname }),
      servername: isHttp ? undefined : u.hostname,
      timeout: REQ_TIMEOUT
    }, (res) => {
      const status = res.statusCode;
      if (status >= 300 && status < 400 && res.headers.location) {
        res.resume();
        httpText(new URL(res.headers.location, url).toString(), method, body, headers, d + 1).then(resolve, reject);
        return;
      }
      const chunks = [];
      res.on('data', (c) => chunks.push(c));
      res.on('end', () => resolve({ status: status, body: Buffer.concat(chunks).toString('utf8') }));
    });
    req.on('timeout', () => req.destroy(new Error('request timeout')));
    req.on('error', reject);
    if (body) { req.write(body); }
    req.end();
  });
}

const html = fs.readFileSync(RUNTIME, 'utf8');
const scriptMatch = html.match(/<script>([\s\S]*?)<\/script>/);
/** runtime.html boot 时 bind+freeze mohenBridge；onResult 必须是固定 dispatcher */
const resultWaiters = {};
const mohenBridge = {
  httpGet: (callId, url, headersJson) => {
    httpText(url, 'GET', null, JSON.parse(headersJson || '{}'))
      .then((r) => window.__mohenHost.onHttpResult(callId,
        JSON.stringify({ ok: true, data: { status: r.status, body: r.body } })))
      .catch((e) => window.__mohenHost.onHttpResult(callId,
        JSON.stringify({ ok: false, error: String(e.message || e) })));
  },
  httpPost: (callId, url, body, headersJson) => {
    httpText(url, 'POST', body, JSON.parse(headersJson || '{}'))
      .then((r) => window.__mohenHost.onHttpResult(callId,
        JSON.stringify({ ok: true, data: { status: r.status, body: r.body } })))
      .catch((e) => window.__mohenHost.onHttpResult(callId,
        JSON.stringify({ ok: false, error: String(e.message || e) })));
  },
  prefsGet: (callId, pid, key, defJson) => {
    window.__mohenHost.onHttpResult(callId, JSON.stringify({ ok: true, data: JSON.parse(defJson || 'null') }));
  },
  prefsSet: (callId) => {
    window.__mohenHost.onHttpResult(callId, JSON.stringify({ ok: true, data: null }));
  },
  onResult: (cid, payloadJson) => {
    const waiter = resultWaiters[cid];
    if (waiter) {
      delete resultWaiters[cid];
      waiter(JSON.parse(payloadJson));
    }
  },
  log: (m) => console.log('  [log]', String(m).substring(0, 120))
};
const window = { mohenBridge: mohenBridge };
new Function('window', 'mohenBridge', scriptMatch[1])(window, mohenBridge);

const pid = 'p_woimh';
window.__mohenHost.loadPlugin(pid, fs.readFileSync(path.join(PLUGINS_DIR, 'woimh.js'), 'utf8'));

let seq = 0;
function invoke(method, args) {
  seq += 1;
  const callId = 'c' + seq;
  return new Promise((res) => {
    resultWaiters[callId] = res;
    window.__mohenHost.invoke(callId, pid, method, JSON.stringify(args || []));
  });
}

async function main() {
  const listRaw = await invoke('fetchPopularManga', [1, {}]);
  const list = listRaw.ok ? listRaw.data : null;
  const items = Array.isArray(list) ? list : (list && list.mangas) || [];
  console.log(`列表 ${items.length} 条，首部《${items[0] && items[0].title}》`);

  const chRaw = await invoke('fetchChapterList', [items[0]]);
  if (!chRaw.ok) { console.log('章节失败', chRaw.error); return; }
  const chapters = chRaw.data;
  console.log(`章节 ${chapters.length}`);

  // 尝试多个章节位置：开头/中间/结尾
  const idxs = [0, 1, Math.floor(chapters.length / 2), chapters.length - 1];
  for (const i of idxs) {
    const ch = chapters[i];
    const pgRaw = await invoke('fetchPageList', [ch]);
    if (pgRaw.ok) {
      const pages = pgRaw.data;
      const n = Array.isArray(pages) ? pages.length : 0;
      const img0 = n ? (pages[0].imageUrl || pages[0].url || '') : '';
      console.log(`章节[${i}]「${ch.name}」→ ${n} 页，首图 ${img0 ? img0.substring(0, 80) : '(空)'}`);
      if (n > 0 && img0) {
        console.log('=> woimh 正文章节有图，源实际可用');
        return;
      }
    } else {
      console.log(`章节[${i}]「${ch.name}」→ 失败: ${String(pgRaw.error).substring(0, 90)}`);
    }
  }
  console.log('=> woimh 多章节均无图，暂不可恢复');
}

main().catch((e) => { console.error('FATAL', e); process.exit(1); });
