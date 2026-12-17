/**
 * v2 筛选桥测试共享 harness：真实 runtime.html + 真实插件 + 忠实 mock 桥。
 * routes: (url, method, body) => { status, body } | null（null=404）
 */
const fs = require('fs');
const path = require('path');
const { DOMParser } = require('linkedom');

globalThis.DOMParser = DOMParser;

const RUNTIME_HTML = path.join(__dirname, '../../..');
const RUNTIME = 'E:/HW/Mohen/entry/src/main/resources/rawfile/plugin/runtime.html';
const PLUGINS_DIR = 'E:/HW/Mohen/plugins-dist';
const FIXTURES = 'C:/Users/11949/AppData/Local/Temp/deveco/probe';

function fixture(name) {
  return fs.readFileSync(path.join(FIXTURES, name), 'utf8');
}

function createHarness(routes) {
  const httpLog = [];
  const bridgeLogs = [];
  /** callId -> resolver；onResult 必须在 boot(freeze) 前固定为 dispatcher */
  const resultWaiters = {};

  function respond(callId, payload) {
    setImmediate(() => window.__mohenHost.onHttpResult(callId, JSON.stringify(payload)));
  }

  function execHttp(callId, method, url, body, headersJson, optsJson) {
    httpLog.push({ method, url, body });
    let hit = null;
    try {
      hit = routes(url, method, body);
    } catch (e) {
      hit = null;
    }
    const status = hit ? (hit.status || 200) : 404;
    const respBody = hit ? hit.body : '';
    setImmediate(() => window.__mohenHost.onHttpResult(callId,
      JSON.stringify({ ok: true, data: { status, body: respBody } })));
  }

  const mohenBridge = {
    httpGet: (callId, url, headersJson, optsJson) => execHttp(callId, 'GET', url, '', headersJson, optsJson),
    httpPost: (callId, url, body, headersJson, optsJson) => execHttp(callId, 'POST', url, body, headersJson, optsJson),
    prefsGet: (callId, pid, key, defJson) => {
      let def = null;
      try {
        def = JSON.parse(defJson);
      } catch (e) { def = null; }
      respond(callId, { ok: true, data: def === null ? '' : def });
    },
    prefsSet: (callId, pid, key, valueJson) => {
      let v = null;
      try {
        v = JSON.parse(valueJson);
      } catch (e) { v = null; }
      respond(callId, { ok: true, data: v });
    },
    /** runtime.html 在 boot 时 bind+freeze 本对象；invoke 里重设 onResult 会静默失败导致挂起。
     *  改为固定 dispatcher，按 callId 派发到 resultWaiters。 */
    onResult: (cid, payloadJson) => {
      const waiter = resultWaiters[cid];
      if (waiter) {
        delete resultWaiters[cid];
        waiter(JSON.parse(payloadJson));
      }
    },
    log: (msg) => bridgeLogs.push(String(msg)),
  };

  const html = fs.readFileSync(RUNTIME, 'utf8');
  const scriptMatch = html.match(/<script>([\s\S]*?)<\/script>/);
  const window = { mohenBridge };
  new Function('window', 'mohenBridge', scriptMatch[1])(window, mohenBridge);
  if (!window.__mohenHost) throw new Error('runtime boot 失败');

  let seq = 0;
  return {
    httpLog,
    bridgeLogs,
    loadPlugin(pid, pluginFile) {
      window.__mohenHost.loadPlugin(pid,
        fs.readFileSync(path.join(PLUGINS_DIR, pluginFile), 'utf8'));
    },
    invoke(pid, method, args) {
      seq += 1;
      const callId = 'c' + seq;
      return new Promise((res) => {
        resultWaiters[callId] = res;
        window.__mohenHost.invoke(callId, pid, method, JSON.stringify(args || []));
      });
    },
  };
}

function fail(msg) {
  console.log('\n*** FAIL: ' + msg);
  process.exit(1);
}

function findReq(httpLog, substr) {
  return httpLog.find((r) => r.url.indexOf(substr) >= 0);
}

module.exports = { createHarness, fail, findReq, fixture, FIXTURES };
