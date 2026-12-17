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
let loginOk = false; // 阶段 3 置 true：登录成功，走列表解析
function execHttp(callId, method, url, body, headersJson, optsJson) {
  httpLog.push({ method, url, body, headers: JSON.parse(headersJson), opts: JSON.parse(optsJson || '{}') });
  let status = 200;
  let respBody = '{}';
  if (url === 'http://68.183.234.72/init') {
    respBody = JSON.stringify({ addresses: ['104.19.53.76'] });
  } else if (url.indexOf('auth/sign-in') >= 0) {
    if (loginOk) {
      respBody = JSON.stringify({ code: 200, message: 'success', data: { token: 'tok123' } });
    } else {
      status = 400;
      respBody = JSON.stringify({ code: 400, message: 'invalid email or password' });
    }
  } else if (url.indexOf('comics?') >= 0 && url.indexOf('s=dd') >= 0) {
    respBody = JSON.stringify({
      code: 200, message: 'success',
      data: {
        comics: {
          page: 1, pages: 2, limit: 20,
          docs: [
            { _id: 'a1', title: '被屏蔽的恋爱漫画', thumb: { fileServer: 'https://s1.example.com', path: 'a.jpg' }, categories: ['爱情'], tags: [] },
            { _id: 'a2', title: '保留的搞笑漫画', thumb: { fileServer: 'https://s1.example.com', path: 'b.jpg' }, categories: ['搞笑'], tags: [] },
            { _id: 'a3', title: 'tag命中屏蔽', thumb: { fileServer: 'https://s1.example.com', path: 'c.jpg' }, categories: ['日常'], tags: ['全彩', '禁词'] }
          ]
        }
      }
    });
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
const resultWaiters = {}; // runtime.html boot 时 bind+freeze onResult；必须是固定 dispatcher
const mohenBridge = {
  httpGet: (callId, url, headersJson, optsJson) => execHttp(callId, 'GET', url, '', headersJson, optsJson),
  httpPost: (callId, url, body, headersJson, optsJson) => execHttp(callId, 'POST', url, body, headersJson, optsJson),
  prefsGet,
  prefsSet,
  onResult: (cid, payloadJson) => {
    const waiter = resultWaiters[cid];
    if (waiter) {
      delete resultWaiters[cid];
      waiter(payloadJson);
    }
  },
  log: (msg) => bridgeLogs.push(String(msg)),
};

// ===== 执行真实 runtime.html =====
const html = fs.readFileSync('E:/HW/Mohen/entry/src/main/resources/rawfile/plugin/runtime.html', 'utf8');
const scriptMatch = html.match(/<script>([\s\S]*?)<\/script>/);
if (!scriptMatch) {
  throw new Error('runtime.html 无 script');
}
const window = { mohenBridge };
// js 侧顶层用 var 声明（IIFE 内），直接 Function 执行，全局给 mohenBridge
const bootRuntime = new Function('window', 'mohenBridge', scriptMatch[1]);
bootRuntime(window, mohenBridge);
if (!window.__mohenHost) {
  throw new Error('runtime boot 失败：__mohenHost 未挂载');
}
console.log('== runtime booted ==');
for (const l of bridgeLogs) {
  console.log('  [boot-log]', l);
}

// ===== 装载真实 bika.js =====
const bikaCode = fs.readFileSync('E:/HW/Mohen/mohen-plugins/plugins/bika.js', 'utf8');
window.__mohenHost.loadPlugin('p100207', bikaCode);
console.log('== bika loaded ==');

// ===== 复刻 UI 保存：PluginPrefsStore.setAll（写盘 + 即刻可见）。
// 凭据已脱敏：经环境变量 BIKA_USER / BIKA_PASS 注入，不入库 =====
prefsDisk['p100207'] = {
  username: process.env.BIKA_USER || '', password: process.env.BIKA_PASS || '',
  imageQuality: 'low', channel: '2', blocklist: ''
};
console.log('== UI 保存账密 + imageQuality=low + channel=2（p100207.json） ==');

// ===== invoke fetchPopularManga（调试台等价路径） =====
const resultPromise = new Promise((res) => {
  resultWaiters['c1'] = (payloadJson) => {
    const env = JSON.parse(payloadJson);
    console.log('== invoke 结果 ==');
    console.log(JSON.stringify(env).substring(0, 400));
    res(env);
  };
});
window.__mohenHost.invoke('c1', 'p100207', 'fetchPopularManga', '[1]');

resultPromise.then((env) => {
  console.log('== HTTP 请求序列 ==');
  for (const r of httpLog) {
    console.log(`  ${r.method} ${r.url}${r.opts && r.opts.resolve ? '  [resolve:' + r.opts.resolve.ip + ']' : ''}`);
  }
  console.log('== 桥日志 ==');
  for (const l of bridgeLogs) {
    console.log('  ', l);
  }
  if (env && env.ok === false && String(env.error).indexOf('未配置') >= 0) {
    console.log('\n*** FAIL: 沙箱读 prefs 得到空 —— runtime.html/bika.js 层有 bug');
    process.exit(1);
  }
  const signIn = httpLog.find((r) => r.url.indexOf('auth/sign-in') >= 0);
  if (!signIn) {
    console.log('\n*** FAIL: 登录请求未发出');
    process.exit(1);
  }
  // v2 断言：动态头来自 prefs（imageQuality=low / app-channel=2）+ resolve 分流直连
  if (signIn.headers['image-quality'] !== 'low') {
    console.log('\n*** FAIL: image-quality 头未跟随 prefs（实际: ' + signIn.headers['image-quality'] + '）');
    process.exit(1);
  }
  if (signIn.headers['app-channel'] !== '2') {
    console.log('\n*** FAIL: app-channel 头未跟随 prefs');
    process.exit(1);
  }
  if (!signIn.opts || !signIn.opts.resolve || signIn.opts.resolve.ip !== '104.19.53.76') {
    console.log('\n*** FAIL: 分流 2 未走 resolve 直连: ' + JSON.stringify(signIn.opts));
    process.exit(1);
  }
  console.log('*** PASS(1/2): 登录已发出；image-quality=low、app-channel=2、resolve=104.19.53.76 均正确');

  // ===== 阶段 2：切分流 1（UI 改 channel=1 并保存）→ 请求不带 resolve =====
  httpLog.length = 0;
  prefsDisk['p100207'].channel = '1';
  const p2 = new Promise((res) => {
    resultWaiters['c2'] = (payloadJson) => res(JSON.parse(payloadJson));
  });
  window.__mohenHost.invoke('c2', 'p100207', 'fetchPopularManga', '[1]');
  p2.then((env2) => {
    const signIn2 = httpLog.find((r) => r.url.indexOf('auth/sign-in') >= 0);
    if (!signIn2) {
      console.log('\n*** FAIL(分流1): 登录请求未发出: ' + JSON.stringify(env2).substring(0, 200));
      process.exit(1);
    }
    if (signIn2.headers['app-channel'] !== '1') {
      console.log('\n*** FAIL(分流1): app-channel 未切 1');
      process.exit(1);
    }
    if (signIn2.opts && signIn2.opts.resolve) {
      console.log('\n*** FAIL(分流1): 不应带 resolve: ' + JSON.stringify(signIn2.opts));
      process.exit(1);
    }
    console.log('*** PASS(2/2): 分流 1 = 系统 DNS 直连（无 resolve），app-channel=1');

    // ===== 阶段 3：屏蔽词过滤（blocklist=爱情,禁词；登录成功走列表解析） =====
    loginOk = true;
    prefsDisk['p100207'].channel = '2';
    prefsDisk['p100207'].blocklist = '爱情，禁词';
    const p3 = new Promise((res) => {
      resultWaiters['c3'] = (payloadJson) => res(JSON.parse(payloadJson));
    });
    window.__mohenHost.invoke('c3', 'p100207', 'fetchPopularManga', '[1]');
    p3.then((env3) => {
      if (!env3.ok) {
        console.log('\n*** FAIL(屏蔽词): ' + JSON.stringify(env3).substring(0, 200));
        process.exit(1);
      }
      const titles = env3.data.mangas.map((m) => m.title);
      if (titles.length !== 1 || titles[0] !== '保留的搞笑漫画') {
        console.log('\n*** FAIL(屏蔽词): 过滤结果不符: ' + JSON.stringify(titles));
        process.exit(1);
      }
      console.log('*** PASS(3/3): 屏蔽词过滤正确（tags+categories 均命中，保留 1/3）');
      console.log('\n*** ALL PASS: v2 动态头 + 分流路由 + 屏蔽词全链路正确');
      process.exit(0);
    });
  });
});
