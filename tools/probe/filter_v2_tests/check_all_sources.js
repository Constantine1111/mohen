/**
 * 全源实网自检（PC 侧，2026-12-09）
 * 真实 runtime.html + plugins-dist 全部插件 + 真实网络（与用户网络同出口）。
 * 链路对齐 App「全部源自检」：meta → 列表(推荐) → 详情 → 章节 → 页图 → 首图地址；
 * 另附首图可达性探测（信息项，带插件 reqHeaders）。
 * 覆盖：9 个在架源 + 3 个已下架源（观察是否恢复）。
 */
const fs = require('fs');
const path = require('path');
const http = require('http');
const https = require('https');
const { DOMParser } = require('linkedom');

globalThis.DOMParser = DOMParser;

const RUNTIME = 'E:/HW/Mohen/entry/src/main/resources/rawfile/plugin/runtime.html';
const PLUGINS_DIR = 'E:/HW/Mohen/plugins-dist';

const ACTIVE = ['mh1234', 'guazi', 'mh160', 'jiuling', 'zazhimi', 'kanman', 'bika', 'baozimh', 'dogemanga'];
const DELISTED = ['copymanga', 'woimh', 'mangadex'];

/**
 * 哔咔登录态注入（其余源零 prefs）。凭据脱敏优先级：
 *   1) 环境变量 BIKA_USER / BIKA_PASS（CI / 临时覆盖）
 *   2) 本地凭据文件 .local-credentials.json（本目录，已 gitignore，不入库）
 * 两者都没有时留空 → bika 自检给出「未配置账号」的业务提示（预期，非故障）。
 */
function loadLocalCredentials() {
  const cred = {
    username: process.env.BIKA_USER || '',
    password: process.env.BIKA_PASS || ''
  };
  if (!cred.username || !cred.password) {
    const localPath = path.join(__dirname, '.local-credentials.json');
    try {
      if (fs.existsSync(localPath)) {
        const j = JSON.parse(fs.readFileSync(localPath, 'utf8'));
        const bika = j.bika || {};
        if (!cred.username && bika.username) cred.username = bika.username;
        if (!cred.password && bika.password) cred.password = bika.password;
      }
    } catch (e) {
      console.warn('[warn] 本地凭据文件读取失败:', String(e.message || e));
    }
  }
  return cred;
}
const LOCAL_CRED = loadLocalCredentials();
const PREFS_INJECT = {
  bika: { username: LOCAL_CRED.username, password: LOCAL_CRED.password, channel: '2' }
};

const DEFAULT_HEADERS = {
  'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36'
};

const REQ_TIMEOUT = 20000;
const SRC_TIMEOUT = 180000;

/** GET/POST 文本请求（跟随重定向 ≤5；支持 http/https 与 opts.resolve 静态 DNS） */
function httpText(url, method, body, headers, opts, depth) {
  const d = depth || 0;
  const o = opts || {};
  return new Promise((resolve, reject) => {
    if (d > 5) {
      reject(new Error('too many redirects'));
      return;
    }
    const u = new URL(url);
    const lib = u.protocol === 'http:' ? http : https;
    const isHttp = lib === http;
    const resolveOpt = o.resolve && o.resolve.ip ? o.resolve : null;
    const hostname = resolveOpt ? resolveOpt.ip : u.hostname;
    const port = resolveOpt
      ? (resolveOpt.port || (isHttp ? 80 : 443))
      : (u.port || (isHttp ? 80 : 443));
    const req = lib.request({
      hostname: hostname,
      port: port,
      path: u.pathname + u.search,
      method: method,
      headers: Object.assign({}, headers, { Host: u.hostname }),
      servername: isHttp ? undefined : u.hostname,
      timeout: REQ_TIMEOUT
    }, (res) => {
      const status = res.statusCode;
      if (status >= 300 && status < 400 && res.headers.location) {
        res.resume();
        const next = new URL(res.headers.location, url).toString();
        httpText(next, method, body, headers, o, d + 1).then(resolve, reject);
        return;
      }
      const chunks = [];
      let total = 0;
      res.on('data', (c) => {
        chunks.push(c);
        total += c.length;
        if (total > 4 * 1024 * 1024) {
          req.destroy();
        }
      });
      res.on('end', () => resolve({ status: status, body: Buffer.concat(chunks).toString('utf8') }));
      res.on('close', () => {
        if (chunks.length && !res.complete) {
          resolve({ status: status, body: Buffer.concat(chunks).toString('utf8') });
        }
      });
    });
    req.on('timeout', () => {
      req.destroy(new Error('request timeout (' + REQ_TIMEOUT + 'ms)'));
    });
    req.on('error', reject);
    if (body) {
      req.write(body);
    }
    req.end();
  });
}

/**
 * 首图可达性探测（信息项）：Range 取首 1KB、拿到状态码即判定，不下载完整图体。
 * 稳健化（针对偶发 ECONNRESET）：
 *  1. 不再拿 status 就 req.destroy() 硬断——那会对服务端发 RST，反招 ECONNRESET；
 *     改 res.resume() 把 1KB 自然消费完、连接正常关闭。
 *  2. 瞬时网络错误（ECONNRESET/socket hang up/ETIMEDOUT…）指数退避重试，最多 3 次。
 *  3. 协议自适应 http/https（原写死 https，遇 http 首图直接抛错）。
 */
const PROBE_RETRIES = 3;
const PROBE_RETRY_DELAY = 150;

function probeImageOnce(url, headers) {
  return new Promise((resolve) => {
    let settled = false;
    let req = null;
    const done = (r) => {
      if (!settled) {
        settled = true;
        resolve(r);
      }
    };
    try {
      const u = new URL(url);
      const isHttp = u.protocol === 'http:';
      const lib = isHttp ? http : https;
      req = lib.request({
        hostname: u.hostname,
        port: u.port || (isHttp ? 80 : 443),
        path: u.pathname + u.search,
        method: 'GET',
        headers: Object.assign({}, headers, { Host: u.hostname, Range: 'bytes=0-1023' }),
        servername: isHttp ? undefined : u.hostname,
        timeout: 15000
      }, (res) => {
        // 拿到状态码即判定；res.resume() 让 1KB 正常流干，避免 RST
        done({ status: res.statusCode });
        res.on('error', () => {}); // 关闭阶段的残包错误忽略（已拿到 status）
        res.resume();
      });
      req.on('timeout', () => {
        req.destroy();
        done({ status: 0, error: 'timeout', transient: true });
      });
      req.on('error', (e) => {
        const msg = e.message || String(e);
        const transient = /ECONNRESET|socket hang up|ETIMEDOUT|ECONNREFUSED|EHOSTUNREACH|ENETUNREACH|EPIPE|EAI_AGAIN/i.test(msg);
        done({ status: 0, error: msg, transient: transient });
      });
      req.end();
    } catch (e) {
      done({ status: 0, error: String(e), transient: true });
    }
  });
}

function probeImage(url, headers) {
  return (async () => {
    let last = { status: 0, error: 'unknown' };
    for (let i = 0; i < PROBE_RETRIES; i += 1) {
      last = await probeImageOnce(url, headers);
      if (last.status > 0) {
        return last; // 拿到 HTTP 状态码即成功（含 4xx/5xx，交上层标注异常）
      }
      if (!last.transient || i === PROBE_RETRIES - 1) {
        return last; // 非瞬时错误（如证书/DNS 永久失败）或重试耗尽，不再试
      }
      await new Promise((r) => setTimeout(r, PROBE_RETRY_DELAY * (i + 1)));
    }
    return last;
  })();
}

/** 实网 harness：桥回调走真实 https */
function createLiveHarness() {
  const html = fs.readFileSync(RUNTIME, 'utf8');
  const scriptMatch = html.match(/<script>([\s\S]*?)<\/script>/);
  if (!scriptMatch) {
    throw new Error('runtime.html 无脚本');
  }
  const prefsStore = {};
  const bridgeLogs = [];
  /** invoke 的 callId -> resolver；onResult dispatcher 按 id 精确派发，避免并发串扰 */
  const resultWaiters = {};
  /**
   * v0.9.6 安全加固后：runtime 内部 prefs.get 调 bridgePrefsGet(id, token, ...)，
   * 第二参是 loadPlugin 下发的 token（桥层只认 token→pid 映射，不信任 JS 传的 pid）。
   * harness 必须忠实维护 token→pid 双向映射，否则 prefsGet 把 token 当 pid，
   * pid.replace() 拿到 undefined → TypeError（bika 强依赖 prefs 故独有此症状）。
   */
  const tokenByPid = {};
  const pidByToken = {};

  const mohenBridge = {
    httpGet: (callId, url, headersJson, optsJson) => {
      const headers = JSON.parse(headersJson || '{}');
      let opts = {};
      try {
        opts = JSON.parse(optsJson || '{}');
      } catch (e) {
      }
      httpText(url, 'GET', null, headers, opts)
        .then((r) => window.__mohenHost.onHttpResult(callId,
          JSON.stringify({ ok: true, data: { status: r.status, body: r.body } })))
        .catch((e) => window.__mohenHost.onHttpResult(callId,
          JSON.stringify({ ok: false, error: String(e.message || e) })));
    },
    httpPost: (callId, url, body, headersJson, optsJson) => {
      const headers = JSON.parse(headersJson || '{}');
      let opts = {};
      try {
        opts = JSON.parse(optsJson || '{}');
      } catch (e) {
      }
      httpText(url, 'POST', body, headers, opts)
        .then((r) => window.__mohenHost.onHttpResult(callId,
          JSON.stringify({ ok: true, data: { status: r.status, body: r.body } })))
        .catch((e) => window.__mohenHost.onHttpResult(callId,
          JSON.stringify({ ok: false, error: String(e.message || e) })));
    },
    /** 第二参是 token（非 pid），按 token→pid 反查，与原生 JSRuntimeHub 一致 */
    prefsGet: (callId, token, key, defJson) => {
      const pid = pidByToken[token] || '';
      let v;
      const inject = PREFS_INJECT[pid.replace(/^p_/, '')];
      if (inject && Object.prototype.hasOwnProperty.call(inject, key)) {
        v = inject[key];
      } else if (prefsStore[pid] && Object.prototype.hasOwnProperty.call(prefsStore[pid], key)) {
        v = prefsStore[pid][key];
      } else {
        try {
          v = JSON.parse(defJson);
        } catch (e) {
          v = '';
        }
      }
      window.__mohenHost.onHttpResult(callId, JSON.stringify({ ok: true, data: v }));
    },
    prefsSet: (callId, token, key, valueJson) => {
      const pid = pidByToken[token] || '';
      if (!prefsStore[pid]) {
        prefsStore[pid] = {};
      }
      try {
        prefsStore[pid][key] = JSON.parse(valueJson);
      } catch (e) {
        prefsStore[pid][key] = valueJson;
      }
      window.__mohenHost.onHttpResult(callId, JSON.stringify({ ok: true, data: null }));
    },
    /**
     * 稳定 dispatcher：runtime.html 在 boot 时执行
     *   bridgeOnResult = mohenBridge.onResult.bind(mohenBridge)  // :26
     *   Object.freeze(mohenBridge)                              // :29
     * 内部一律调用 boot 时捕获的绑定引用。若像旧版那样在 invoke() 里
     * 重设 mohenBridge.onResult，因对象已冻结赋值静默失败，callback 永不触发，
     * 所有 invoke 挂起直到 SRC_TIMEOUT → 假 ✗。这里改为固定 dispatcher，
     * 按 callId 从 resultWaiters 取 resolver 派发。
     */
    onResult: (cid, payloadJson) => {
      const waiter = resultWaiters[cid];
      if (waiter) {
        delete resultWaiters[cid];
        waiter(JSON.parse(payloadJson));
      }
    },
    log: (msg) => bridgeLogs.push(String(msg))
  };

  const window = { mohenBridge: mohenBridge };
  new Function('window', 'mohenBridge', scriptMatch[1])(window, mohenBridge);
  if (!window.__mohenHost) {
    throw new Error('runtime boot 失败');
  }

  let seq = 0;
  return {
    bridgeLogs: bridgeLogs,
    loadPlugin(pid, file) {
      this.loadPluginCode(pid, fs.readFileSync(path.join(PLUGINS_DIR, file), 'utf8'));
    },
    /** 直接装载源码（离线回归用，不依赖 plugins-dist 文件）；分配 token 并双向登记 */
    loadPluginCode(pid, code) {
      const token = 'harness_tok_' + pid;
      tokenByPid[pid] = token;
      pidByToken[token] = pid;
      window.__mohenHost.loadPlugin(pid, code, token);
    },
    invoke(pid, method, args) {
      seq += 1;
      const callId = 'c' + seq;
      return new Promise((res) => {
        resultWaiters[callId] = res;
        window.__mohenHost.invoke(callId, pid, method, JSON.stringify(args || []), tokenByPid[pid]);
      });
    }
  };
}

function fmtErr(r) {
  const msg = String(r && r.error ? r.error : JSON.stringify(r));
  return msg.length > 90 ? msg.substring(0, 90) + '…' : msg;
}

async function checkSource(h, key) {
  const pid = 'p_' + key;
  h.loadPlugin(pid, key + '.js');
  const t0 = Date.now();
  const out = { key: key, steps: {}, ok: false };

  const step = async (name, fn) => {
    const r = await fn();
    out.steps[name] = r;
    if (r === null) {
      throw new Error('步骤失败: ' + name + '（见上一行输出）');
    }
    return r;
  };

  try {
    const metaRaw = await h.invoke(pid, 'meta', []);
    const meta = metaRaw.data;
    out.name = meta.name;
    out.version = meta.version;

    let imgHeaders = Object.assign({}, DEFAULT_HEADERS);
    try {
      const hdrRaw = await h.invoke(pid, 'reqHeaders', []);
      if (hdrRaw.ok) {
        imgHeaders = Object.assign({}, DEFAULT_HEADERS, hdrRaw.data);
      }
    } catch (e) {
    }
    out.imgHeaders = imgHeaders;

    let listRaw = await h.invoke(pid, 'fetchPopularManga', [1, {}]);
    if (!listRaw.ok) {
      listRaw = await h.invoke(pid, 'fetchPopularManga', [1]);
    }
    if (!listRaw.ok) {
      console.log(`  ✗ 列表失败: ${fmtErr(listRaw)}`);
      return out;
    }
    const list = listRaw.data;
    const items = Array.isArray(list) ? list : (list.mangas || []);
    if (!Array.isArray(items) || items.length === 0) {
      console.log('  ✗ 列表为空');
      return out;
    }
    const first = items[0];
    console.log(`  · 列表 ${items.length} 条，首部《${first.title}》`);
    out.steps.list = { count: items.length, first: first.title };

    const detRaw = await h.invoke(pid, 'fetchMangaDetails', [first]);
    if (!detRaw.ok) {
      console.log(`  ✗ 详情失败: ${fmtErr(detRaw)}`);
      return out;
    }
    const detail = detRaw.data;
    console.log(`  · 详情《${detail.title}》${detail.author ? ' / ' + detail.author : ''}`);
    out.steps.detail = { title: detail.title, author: detail.author };

    const chRaw = await h.invoke(pid, 'fetchChapterList', [first]);
    if (!chRaw.ok) {
      console.log(`  ✗ 章节失败: ${fmtErr(chRaw)}`);
      return out;
    }
    const chapters = chRaw.data;
    if (!Array.isArray(chapters) || chapters.length === 0) {
      console.log('  ✗ 章节为空');
      return out;
    }
    console.log(`  · 章节 ${chapters.length}（首「${chapters[0].name}」）`);
    out.steps.chapters = { count: chapters.length, first: chapters[0].name };

    const pgRaw = await h.invoke(pid, 'fetchPageList', [chapters[0]]);
    if (!pgRaw.ok) {
      console.log(`  ✗ 页图失败: ${fmtErr(pgRaw)}`);
      return out;
    }
    const pages = pgRaw.data;
    if (!Array.isArray(pages) || pages.length === 0) {
      console.log('  ✗ 页面列表为空');
      return out;
    }
    console.log(`  · 页图 ${pages.length} 页`);
    out.steps.pages = { count: pages.length };

    let imgUrl = '';
    const p0 = pages[0];
    try {
      const imgRaw = await h.invoke(pid, 'fetchPageImage', [chapters[0], p0]);
      if (imgRaw.ok && imgRaw.data) {
        const parsed = imgRaw.data;
        imgUrl = parsed.imageUrl || parsed.url || '';
      }
    } catch (e) {
    }
    if (imgUrl === '') {
      imgUrl = p0.imageUrl || p0.url || '';
    }
    if (imgUrl === '') {
      console.log('  ✗ 首图地址为空');
      return out;
    }

    const probe = await probeImage(imgUrl, imgHeaders);
    const probeStr = probe.status > 0
      ? (probe.status < 400 ? `首图 HTTP ${probe.status}` : `首图 HTTP ${probe.status}（异常）`)
      : `首图探测失败(${probe.error})`;
    console.log(`  · ${probeStr}`);
    out.steps.firstImage = { url: imgUrl, status: probe.status, error: probe.error };

    out.ok = true;
    out.secs = ((Date.now() - t0) / 1000).toFixed(1);
    return out;
  } catch (e) {
    console.log(`  ✗ ${String(e.message || e)}`);
    return out;
  }
}

async function main() {
  const h = createLiveHarness();
  const results = [];
  // 可选单源参数：node check_all_sources.js bika → 只跑指定源（复验用，省去全源 ~4min）
  const only = (process.argv[2] || '').trim();
  const activeKeys = only ? ACTIVE.filter((k) => k === only) : ACTIVE;
  const delistedKeys = only ? DELISTED.filter((k) => k === only) : DELISTED;
  if (only && !activeKeys.length && !delistedKeys.length) {
    console.error(`未知源: ${only}。可选: ${ACTIVE.concat(DELISTED).join(', ')}`);
    process.exit(2);
  }

  console.log(`== 实网自检${only ? '（单源: ' + only + '）' : '（PC 网络，链路对齐 App 全部源自检）'} ==\n`);
  console.log(`—— 在架 ${activeKeys.length} 源 ——`);
  for (const key of activeKeys) {
    console.log(`\n[${key}]`);
    const r = await Promise.race([
      checkSource(h, key),
      new Promise((res) => setTimeout(() => res({ key: key, ok: false, timeout: true }), SRC_TIMEOUT))
    ]);
    results.push(r);
  }

  console.log(`\n—— 已下架 ${delistedKeys.length} 源（观察恢复情况） ——`);
  for (const key of delistedKeys) {
    console.log(`\n[${key}]`);
    const r = await Promise.race([
      checkSource(h, key),
      new Promise((res) => setTimeout(() => res({ key: key, ok: false, timeout: true }), SRC_TIMEOUT))
    ]);
    results.push(r);
  }

  console.log('\n== 汇总 ==');
  const act = results.filter((r) => activeKeys.indexOf(r.key) >= 0);
  const deact = results.filter((r) => delistedKeys.indexOf(r.key) >= 0);
  for (const r of act) {
    console.log(`${r.ok ? '✓' : '✗'} ${r.key}${r.name ? '（' + r.name + '）' : ''}${r.ok ? ' ' + r.secs + 's' : ''}`);
  }
  const passCount = act.filter((r) => r.ok).length;
  console.log(`\n在架源可用 ${passCount}/${activeKeys.length}`);
  for (const r of deact) {
    console.log(`${r.ok ? '⚠ 已恢复' : '✗ 仍不可用'} ${r.key}`);
  }
}

/** 导出 harness / 首图探测供离线回归复用；直接运行时才执行全源实网扫描 */
module.exports = { createLiveHarness, probeImage };

if (require.main === module) {
  main().catch((e) => {
    console.error('FATAL', e);
    process.exit(1);
  });
}
