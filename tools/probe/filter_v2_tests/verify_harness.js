/**
 * check_all_sources.js harness 离线回归（不改真实网络、不碰 plugins-dist）
 *
 * 背景：runtime.html 在 boot 时执行
 *   bridgeOnResult = mohenBridge.onResult.bind(mohenBridge)   // :26
 *   Object.freeze(mohenBridge)                                // :29
 * 旧 harness 在每次 invoke() 里重设 mohenBridge.onResult —— 冻结后赋值静默失败，
 * runtime 内部仍调用 boot 时捕获的空函数，所有 invoke 挂起直到 SRC_TIMEOUT（假 ✗）。
 *
 * 本脚本加载真实 runtime.html，通过 check_all_sources 导出的 createLiveHarness
 * 装载假插件，验证 onResult dispatcher 能正确 resolve / 并发不串扰 / 错误路径不挂起。
 */
const { createLiveHarness } = require('./check_all_sources');

const FAKE_PLUGIN = `
var source = {
  meta: function () { return { name: 'harness-test', version: 1 }; },
  echo: function (x) { return Promise.resolve({ value: x }); },
  boom: function () { return Promise.reject(new Error('boom')); },
  setPref: function (k, v) { return mochen.prefs.set(k, v); },
  getPref: function (k, d) { return mochen.prefs.get(k, d); }
};
`;

const TIMEOUT = 3000;
let pass = 0;
let fail = 0;

function assert(cond, label) {
  if (cond) {
    pass += 1;
    console.log('  ✓ ' + label);
  } else {
    fail += 1;
    console.log('  ✗ ' + label);
  }
}

function withTimeout(p, label) {
  return Promise.race([
    p,
    new Promise((_, rej) =>
      setTimeout(() => rej(new Error('TIMEOUT: ' + label)), TIMEOUT))
  ]);
}

async function settle(promise, label) {
  try {
    return await withTimeout(promise, label);
  } catch (e) {
    return { ok: false, error: e.message, timedOut: /TIMEOUT/.test(e.message) };
  }
}

async function main() {
  const h = createLiveHarness();
  h.loadPluginCode('p_test', FAKE_PLUGIN);

  console.log('== harness onResult 回归 ==\n');

  const meta = await settle(h.invoke('p_test', 'meta', []), 'meta');
  assert(meta.ok === true && meta.data && meta.data.name === 'harness-test',
    '单次 invoke 正常 resolve（onResult dispatcher 生效）');

  const [a, b, c] = await Promise.all([
    settle(h.invoke('p_test', 'echo', ['A']), 'echo A'),
    settle(h.invoke('p_test', 'echo', ['B']), 'echo B'),
    settle(h.invoke('p_test', 'echo', ['C']), 'echo C')
  ]);
  assert(a.data && a.data.value === 'A' && b.data && b.data.value === 'B' &&
    c.data && c.data.value === 'C', '并发 invoke 按 callId 精确派发、无串扰');

  const boom = await settle(h.invoke('p_test', 'boom', []), 'boom');
  assert(boom.ok === false && /boom/.test(boom.error || ''),
    '插件异常经 onResult 返回错误对象（非挂起）');

  const noMethod = await settle(h.invoke('p_test', 'noSuchMethod', []), 'noSuchMethod');
  assert(noMethod.ok === false && /method not found/.test(noMethod.error || ''),
    '方法不存在经 onResult 返回错误（非挂起）');

  const noPlugin = await settle(h.invoke('p_unknown', 'meta', []), 'unknown plugin');
  assert(noPlugin.ok === false && /plugin not loaded|unauthorized/.test(noPlugin.error || ''),
    '未装载插件经 onResult 返回错误（非挂起）');

  // prefs 往返：token→pid 反查正确（v0.9.6 后 bridgePrefsGet 第二参是 token 非 pid）
  const setR = await settle(h.invoke('p_test', 'setPref', ['k1', 'v1']), 'setPref');
  const getR = await settle(h.invoke('p_test', 'getPref', ['k1', 'DEF']), 'getPref');
  assert(setR.ok === true && getR.ok === true && getR.data === 'v1',
    'prefs.set/get 往返正确（token→pid 映射，无 TypeError）');

  console.log('\n' + pass + '/' + (pass + fail) + ' PASS');
  if (fail > 0) {
    process.exit(1);
  }
}

main().catch((e) => {
  console.error('FATAL', e);
  process.exit(1);
});
