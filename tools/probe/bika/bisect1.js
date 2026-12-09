/**
 * 测试真实 runtime.html + 真实 bika.js + 忠实复刻 JSRuntimeHub 桥行为。
 * 目的：隔离「沙箱 prefs 读路径」——UI 已写入 p100207.json（设备实证），
 * 但调试仍报未配置。若本测试 PASS，则 JS 侧（runtime.html+bika.js）无 bug，
 * 问题在 ArkWeb javaScriptProxy 原生桥（methodList 注册/参数序列化）。
 */
const fs = require('fs');

// ===== 忠实复刻原生侧（JSRuntimeHub + PluginPrefsStore） =====

// 模拟 {filesDir}/plugin/prefs/{pluginKey}.json（内存盘）
const prefsDisk = {}; // pluginKey -> record object

function prefsGet(callId, pluginKey, key, defJson) {
  // JSRuntimeHub.onBridgePrefsGet 逐行复刻
  let def = '';
  try {
    const parsed = JSON.parse(defJson);
    if (typeof parsed === 'string' || typeof parsed === 'number' || typeof parsed === 'boolean') {
      def = parsed;
    }
  } catch (e) {
    def = '';
  }
  try {
    const record = prefsDisk[pluginKey] || {};
    const value = record[key] === undefined ? def : record[key];
    respond(callId, { ok: true, data: value });
  } catch (e) {
    respond(callId, { ok: false, error: '偏好读取失败: ' + e.message });
  }
}

function prefsSet(callId, pluginKey, key, valueJson) {
  try {
    const parsed = JSON.parse(valueJson);
    if (typeof parsed !== 'string' && typeof parsed !== 'number' && typeof parsed !== 'boolean') {
      respond(callId, { ok: false, error: '偏好值类型不支持' });
      return;
    }
    if (!prefsDisk[pluginKey]) {
      prefsDisk[pluginKey] = {};
    }
    prefsDisk[pluginKey][key] = parsed;
    respond(callId, { ok: true, data: parsed });
  } catch (e) {
    respond(callId, { ok: false, error: '偏好写入失败: ' + e.message });
  }
}

// 模拟 HTTP 桥：记录请求，返回应答
const httpLog = [];
function execHttp(callId, method, url, body, headersJson, optsJson) {
  httpLog.push({ method, url, body, headers: JSON.parse(headersJson), opts: JSON.parse(optsJson || '{}') });
  let status = 200;
  let respBody = '{}';
  if (url === 'http://68.183.234.72/init') {
    respBody = JSON.stringify({ addresses: ['104.19.53.76'] });
  } else if (url.indexOf('auth/sign-in') >= 0) {
    status = 400;
    respBody = JSON.stringify({ code: 400, message: 'invalid email or password' });
  } else if (url.indexOf('comics') >= 0) {
    status = 401;
    respBody = JSON.stringify({ code: 401, message: 'unauthorized' });
  }
  setImmediate(() => {
    respond(callId, { ok: true, data: { status, body: respBody } });
  });
}

function respond(callId, payload) {
  // 模拟原生 runJavaScript 异步回传
  setImmediate(() => {
    window.__mohenHost.onHttpResult(callId, JSON.stringify(payload));
  });
}

const bridgeLogs = [];
const mohenBridge = {
  httpGet: (callId, url, headersJson, optsJson) => execHttp(callId, 'GET', url, '', headersJson, optsJson),
  httpPost: (callId, url, body, headersJson, optsJson) => execHttp(callId, 'POST', url, body, headersJson, optsJson),
  prefsGet,
  prefsSet,
  onResult: () => {},
  log: (msg) => bridgeLogs.push(String(msg)),
};

// ===== 执行真实 runtime.html =====
const html = fs.readFileSync('E:/HW/Mohen/entry/src/main/resources/rawfile/plugin/runtime.html', 'utf8');
const scriptMatch = html.match(/<script>([\s\S]*?)<\/script>/);
if (!scriptMatch) {
  throw new Error('runtime.html 无 script');
}
const window = { mochenBridge };
console.log("REACHED 94, typeof mohenBridge =", typeof mohenBridge);