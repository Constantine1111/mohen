/** 独立复刻：与 runtime.html 完全一致的工厂装载 + invoke 时机 */
const makeMochen = (pid) => ({
  prefs: { get: (k, d) => Promise.resolve('VAL-' + pid) }
});

// 与 runtime.html loadPlugin 逐字一致（含拼接串）
const code = "var source = { probe: function () { return mochen.prefs.get('k', 'DEF').then(function (v) { return 'value=' + v; }); } };";
const factory = new Function('mohen', String(code) +
  '\n;return (typeof source !== "undefined" && source !== null) ? source : null;');
const inst = factory(makeMochen('pX'));
console.log('loaded:', inst !== null);

// 异步时机后再调（模拟 invoke）
setTimeout(() => {
  inst.probe()
    .then((r) => console.log('probe ->', r))
    .catch((e) => console.log('ERR ->', e.message, e.stack));
}, 10);
