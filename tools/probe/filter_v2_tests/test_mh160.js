/** mh160 v2 筛选桥测试（.kt：CategoryFilter 68 项扁平单选；#listbody 解析；空分类回落热榜） */
const { createHarness, fail, findReq, fixture } = require('./harness');

const LIANZAI = fixture('mh160_lianzai4.html'); // 真实 m 站 /kanmanhua/lianzai/（#listbody）
const HIT = '<div class="itemBox"><a class="title">热榜漫画X</a>' +
  '<a href="/kanmanhua/99001/"><img src="/cover/x.jpg"></a></div>';

const harness = createHarness((url) => {
  if (url.indexOf('zaixian_hit.html') >= 0) return { body: HIT };
  if (url.indexOf('/kanmanhua/lianzai/') >= 0) return { body: LIANZAI };
  if (url.indexOf('searchelxt1e1.aspx') >= 0) return { body: HIT };
  if (url.indexOf('/kanmanhua/') >= 0) return { body: LIANZAI };
  return null;
});

(async () => {
  harness.loadPlugin('p200001', 'mh160.js');
  const meta = await harness.invoke('p200001', 'meta', []);
  if (!meta.ok || meta.data.version !== 2) fail('meta.version != 2');
  console.log('== mh160 v2 loaded ==');

  // ===== 1. fetchFilterList 静态 1 筛选器（68 项）+ 零 HTTP =====
  harness.httpLog.length = 0;
  const defs = await harness.invoke('p200001', 'fetchFilterList', []);
  if (!defs.ok) fail('fetchFilterList 失败: ' + JSON.stringify(defs));
  const list = defs.data;
  if (list.length !== 1) fail('筛选器数量 != 1: ' + list.length);
  const catF = list[0];
  if (catF.type !== 'select' || catF.key !== 'category' || catF.title !== '分类' || catF.def !== '') {
    fail('分类筛选器头不符: ' + JSON.stringify(catF).substring(0, 200));
  }
  if (catF.options.length !== 68) fail('分类应 全部分类+67=68 项: ' + catF.options.length);
  if (catF.options[0].label !== '全部分类' || catF.options[0].value !== '') fail('首项应 全部分类/空: ' + JSON.stringify(catF.options[0]));
  if (catF.options[1].value !== 'lianzai' || catF.options[67].value !== 'weiniang') {
    fail('slug 首尾不符: ' + catF.options[1].value + ' / ' + catF.options[67].value);
  }
  if (harness.httpLog.length !== 0) fail('fetchFilterList 不应发 HTTP');
  console.log('*** PASS(1/5): fetchFilterList 静态 1 筛选器（全部分类+67 slug=68），零 HTTP');

  // ===== 2. 分类 lianzai → m 站 /kanmanhua/lianzai/（补尾斜杠）解析 #listbody =====
  harness.httpLog.length = 0;
  const r2 = await harness.invoke('p200001', 'fetchSearchManga',
    [1, '', { category: 'lianzai' }]);
  if (!r2.ok) fail('分类失败: ' + JSON.stringify(r2));
  const req2 = harness.httpLog[0];
  if (req2.url.indexOf('https://m.mh160mh.com/kanmanhua/lianzai/') < 0) {
    fail('分类 URL 应为 m 站 + 尾斜杠: ' + req2.url);
  }
  if (req2.url.indexOf('/kanmanhua/lianzai//') >= 0) fail('不应出现双斜杠: ' + req2.url);
  if (r2.data.mangas.length === 0) fail('真实 #listbody 页解析不应为空');
  if (r2.data.mangas[0].url.indexOf('https://www.mh160mh.com/kanmanhua/') !== 0) {
    fail('条目应为 www 域详情 URL: ' + r2.data.mangas[0].url);
  }
  if (r2.data.hasNextPage !== false) fail('#listbody 单页应 hasNextPage=false（.kt 同款）');
  console.log('*** PASS(2/5): 分类 lianzai → GET m 站 /kanmanhua/lianzai/ → ' +
    r2.data.mangas.length + ' 条（真实 #listbody 解析，单页）');

  // ===== 3. 全部分类（空值）→ 回落 zaixian_hit.html 热榜（.kt 同款） =====
  harness.httpLog.length = 0;
  const r3 = await harness.invoke('p200001', 'fetchSearchManga', [1, '', { category: '' }]);
  if (!r3.ok) fail('回落失败: ' + JSON.stringify(r3));
  const req3 = harness.httpLog[0];
  if (req3.url.indexOf('https://m.mh160mh.com/kanmanhua/zaixian_hit.html') < 0) {
    fail('空分类应回落 zaixian_hit.html: ' + req3.url);
  }
  if (req3.url.indexOf('zaixian_hit.html/') >= 0) fail('.html 回落不应补尾斜杠: ' + req3.url);
  if (r3.data.mangas[0].title !== '热榜漫画X') fail('回落解析不符: ' + JSON.stringify(r3.data.mangas[0]));
  console.log('*** PASS(3/5): 全部分类（空）→ 回落 /kanmanhua/zaixian_hit.html（itemBox 解析）');

  // ===== 4. 非默认 slug（如 weiniang）同样拼尾斜杠 =====
  harness.httpLog.length = 0;
  const r4 = await harness.invoke('p200001', 'fetchSearchManga', [1, '', { category: 'weiniang' }]);
  if (!r4.ok) fail('weiniang 失败: ' + JSON.stringify(r4));
  const req4 = harness.httpLog[0];
  if (req4.url.indexOf('/kanmanhua/weiniang/') < 0) fail('weiniang URL 不符: ' + req4.url);
  console.log('*** PASS(4/5): 非默认 slug → /kanmanhua/weiniang/');

  // ===== 5. 关键词 → www 搜索 searchelxt1e1.aspx（不变） =====
  harness.httpLog.length = 0;
  const r5 = await harness.invoke('p200001', 'fetchSearchManga',
    [1, '斗破', { category: 'lianzai' }]);
  if (!r5.ok) fail('关键词搜索失败: ' + JSON.stringify(r5));
  const req5 = harness.httpLog[0];
  if (req5.url.indexOf('https://www.mh160mh.com/statics/searchelxt1e1.aspx?key=' + encodeURIComponent('斗破')) < 0) {
    fail('关键词应走 www 搜索端点: ' + req5.url);
  }
  if (req5.url.indexOf('page=1') < 0) fail('page 参数不符: ' + req5.url);
  console.log('*** PASS(5/5): 关键词 → www searchelxt1e1.aspx?key=斗破&page=1（不变）');

  console.log('\n*** ALL PASS: mh160 v2 筛选（68 项静态/尾斜杠/#listbody/空回落/关键词旁路）');
  process.exit(0);
})();
