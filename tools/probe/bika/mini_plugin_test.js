/** 迷你插件隔离测试：验证 runtime.html 工厂装载 + invoke 闭包是否正常 */
const fs = require('fs');

const bridgeLogs = [];
const calls = [];
const resultWaiters = {}; // runtime.html boot 时 bind+freeze；onResult 必须是固定 dispatcher
const mohenBridge = {
  prefsGet: (callId, pid, key, defJson) => {
    calls.push({ op: 'prefsGet', pid, key, defJson });
    setImmediate(() => {
      window.__mohenHost.onHttpResult(callId, JSON.stringify({ ok: true, data: 'hello-from-prefs' }));
    });
  },
  prefsSet: () => {},
  httpGet: () => {},
  httpPost: () => {},
  onResult: (cid, payloadJson) => {
    const waiter = resultWaiters[cid];
    if (waiter) {
      delete resultWaiters[cid];
      waiter(JSON.parse(payloadJson));
    }
  },
  log: (m) => bridgeLogs.push(String(m)),
};

const html = fs.readFileSync('E:/HW/Mohen/entry/src/main/resources/rawfile/plugin/runtime.html', 'utf8');
const script = html.match(/<script>([\s\S]*?)<\/script>/)[1];
const window = { mohenBridge };
const boot = new Function('window', 'mohenBridge', script);
boot(window, mohenBridge);

// 迷你插件：invoke 时读 prefs
const miniCode = "var source = { probe: function () { return mochen.prefs.get('k', 'DEF').then(function (v) { return 'value=' + v; }); } };";
window.__mohenHost.loadPlugin('pX', miniCode);

const p = new Promise((res) => {
  resultWaiters['c1'] = (env) => {
    console.log('onResult:', JSON.stringify(env));
    res(env);
  };
});
window.__mohenHost.invoke('c1', 'pX', 'probe', '[]');
p.then((env) => {
  console.log('calls:', JSON.stringify(calls));
  console.log('logs:', bridgeLogs);
});
