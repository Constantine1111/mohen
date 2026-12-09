/** zazhimi v2 筛选桥测试（.kt：Header + TypeFilter + BrandFilter；lists.php/search.php） */
const { createHarness, fail, findReq, fixture } = require('./harness');

const LISTS = fixture('zazhimi_lists.json');   // lists.php 真实响应（magazine[] 20 条）
const SEARCH2 = fixture('zazhimi_search2.json'); // search.php 命中响应

const harness = createHarness((url) => {
  if (url.indexOf('/lists.php?') >= 0) return { body: LISTS };
  if (url.indexOf('/search.php?') >= 0) return { body: SEARCH2 };
  return null;
});

(async () => {
  harness.loadPlugin('p200006', 'zazhimi.js');
  const meta = await harness.invoke('p200006', 'meta', []);
  if (!meta.ok || meta.data.version !== 2) fail('meta.version != 2');
  console.log('== zazhimi v2 loaded ==');

  // ===== 1. fetchFilterList 静态 3 筛选器 + 零 HTTP =====
  harness.httpLog.length = 0;
  const defs = await harness.invoke('p200006', 'fetchFilterList', []);
  if (!defs.ok) fail('fetchFilterList 失败: ' + JSON.stringify(defs));
  const list = defs.data;
  if (list.length !== 3) fail('筛选器数量 != 3: ' + list.length);
  const [head, typeF, brandF] = list;
  if (head.type !== 'header' || head.title !== '筛选条件（搜索关键字时无效）') fail('Header 不符: ' + JSON.stringify(head));
  if (typeF.type !== 'select' || typeF.key !== 'type' || typeF.def !== '6' || typeF.options.length !== 6) {
    fail('分类筛选器不符（6 项，def=6 女装服饰）: ' + JSON.stringify(typeF));
  }
  if (brandF.type !== 'select' || brandF.key !== 'brand' || brandF.def !== '' || brandF.options.length !== 19) {
    fail('品牌筛选器不符（全部+18=19）: ' + JSON.stringify(brandF.options.length));
  }
  if (harness.httpLog.length !== 0) fail('fetchFilterList 不应发 HTTP');
  console.log('*** PASS(1/4): fetchFilterList 静态 3 筛选器（Header/分类6/品牌全部+19），零 HTTP');

  // ===== 2. 筛选 → lists.php?c&m&p&s=20（真实响应解析 magazine[]） =====
  harness.httpLog.length = 0;
  const r2 = await harness.invoke('p200006', 'fetchSearchManga',
    [1, '', { type: '8', brand: '36' }]);
  if (!r2.ok) fail('筛选失败: ' + JSON.stringify(r2));
  const req2 = findReq(harness.httpLog, '/lists.php?');
  if (!req2) fail('未请求 lists.php: ' + harness.httpLog.map((r) => r.url).join(', '));
  if (req2.url.indexOf('c=8') < 0 || req2.url.indexOf('m=36') < 0) fail('c/m 参数不符: ' + req2.url);
  if (req2.url.indexOf('p=1') < 0 || req2.url.indexOf('s=20') < 0) fail('分页参数不符: ' + req2.url);
  if (r2.data.mangas.length !== 20) fail('真实 lists.json 应解析 20 条，实际 ' + r2.data.mangas.length);
  if (r2.data.hasNextPage !== true) fail('20 条应 hasNextPage=true（≥20）');
  console.log('*** PASS(2/4): 筛选 → lists.php?c=8&m=36&p=1&s=20 → 20 条（真实响应）');

  // ===== 3. 默认 type=6、brand 空 → m= 空串仍传参（.kt 同款） =====
  harness.httpLog.length = 0;
  const r3 = await harness.invoke('p200006', 'fetchSearchManga', [3, '', {}]);
  if (!r3.ok) fail('默认筛选失败: ' + JSON.stringify(r3));
  const req3 = findReq(harness.httpLog, '/lists.php?');
  if (req3.url.indexOf('c=6') < 0 || req3.url.indexOf('m=&') < 0) fail('默认参数不符: ' + req3.url);
  if (req3.url.indexOf('p=3') < 0) fail('p=3 翻页不符: ' + req3.url);
  console.log('*** PASS(3/4): 默认 c=6/m 空/p 翻页正确');

  // ===== 4. 关键词 → search.php?k&p&s=20（筛选无效） =====
  harness.httpLog.length = 0;
  const r4 = await harness.invoke('p200006', 'fetchSearchManga',
    [1, '美甲', { type: '8', brand: '36' }]);
  if (!r4.ok) fail('关键词搜索失败: ' + JSON.stringify(r4));
  const req4 = findReq(harness.httpLog, '/search.php?');
  if (!req4) fail('未请求 search.php: ' + harness.httpLog.map((r) => r.url).join(', '));
  if (req4.url.indexOf('k=' + encodeURIComponent('美甲')) < 0) fail('k 参数不符: ' + req4.url);
  if (findReq(harness.httpLog, '/lists.php?')) fail('关键词搜索不应走 lists.php');
  console.log('*** PASS(4/4): 关键词 → search.php?k=美甲（筛选无效）');

  console.log('\n*** ALL PASS: zazhimi v2 筛选（静态声明/lists 参数/默认值/关键词旁路）');
  process.exit(0);
})();
