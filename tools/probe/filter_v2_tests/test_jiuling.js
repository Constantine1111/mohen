/** jiuling v2 筛选桥测试（SinMH.kt：动态分类组 .filter-nav + SortFilter；抓取失败降级） */
const { createHarness, fail, findReq, fixture } = require('./harness');

const LIST = fixture('jiuling_list.html'); // 真实 /list/ 页（.filter-nav 8 组 + #contList）

function makeHarness(routes) {
  return createHarness(routes);
}

(async () => {
  const harness = makeHarness((url) => {
    if (url.endsWith('/list/') || url.indexOf('/list/?') >= 0 || url.indexOf('/list/?page=') >= 0) return { body: LIST };
    if (url.indexOf('/list/') >= 0) return { body: LIST };
    if (url.indexOf('/search/') >= 0) return { body: LIST };
    return null;
  });

  harness.loadPlugin('p200008', 'jiuling.js');
  const meta = await harness.invoke('p200008', 'meta', []);
  if (!meta.ok || meta.data.version !== 2) fail('meta.version != 2');
  console.log('== jiuling v2 loaded ==');

  // ===== 1. fetchFilterList 动态分类（GET /list/ 解析 .filter-nav 8 组） =====
  harness.httpLog.length = 0;
  const defs = await harness.invoke('p200008', 'fetchFilterList', []);
  if (!defs.ok) fail('fetchFilterList 失败: ' + JSON.stringify(defs));
  const list = defs.data;
  // 8 组分类 → header + cat0..cat7 + sort = 10
  if (list.length !== 10) fail('筛选器数量应 header+8cat+sort=10: ' + list.length);
  if (list[0].type !== 'header' || list[0].title !== '分类筛选（搜索文本时无效）') {
    fail('Header 不符: ' + JSON.stringify(list[0]));
  }
  const cat0 = list[1];
  if (cat0.key !== 'cat0' || cat0.title !== '按类型' || cat0.def !== '' || cat0.options.length !== 5) {
    fail('cat0（按类型 全部+4=5）不符: ' + JSON.stringify(cat0).substring(0, 300));
  }
  if (cat0.options[1].value !== 'ertong' || cat0.options[1].label !== '儿童漫画') {
    fail('cat0 第二项应 ertong/儿童漫画: ' + JSON.stringify(cat0.options[1]));
  }
  const cat1 = list[2];
  if (cat1.key !== 'cat1' || cat1.title !== '按地区') fail('cat1 应为 按地区: ' + JSON.stringify(cat1.title));
  const sortF = list[9];
  if (sortF.key !== 'sort' || sortF.def !== 'post/' || sortF.options.length !== 6) {
    fail('排序筛选器不符（6 项含符号+尾斜杠）: ' + JSON.stringify(sortF));
  }
  if (sortF.options[4].value !== 'click/') fail('排序第 5 项应 click/: ' + JSON.stringify(sortF.options[4]));
  const navReq = findReq(harness.httpLog, '/list/');
  if (!navReq) fail('应请求 /list/ 抓取分类');
  console.log('*** PASS(1/5): fetchFilterList 动态分类 → GET /list/ → 8 组（cat0..cat7，def=全部）+ 排序 6 项');

  // ===== 2. 分类缓存（第二次零 HTTP） =====
  harness.httpLog.length = 0;
  const defs2 = await harness.invoke('p200008', 'fetchFilterList', []);
  if (!defs2.ok || defs2.data.length !== 10) fail('缓存 fetchFilterList 失败');
  if (harness.httpLog.length !== 0) fail('分类应缓存，不应再发 HTTP');
  console.log('*** PASS(2/5): 分类缓存生效（第二次 fetchFilterList 零 HTTP）');

  // ===== 3. 组合筛选 → /list/{cat1}-{cat2}-…-{sort}/?page=N（.kt joinTo 构造） =====
  harness.httpLog.length = 0;
  const r3 = await harness.invoke('p200008', 'fetchSearchManga',
    [1, '', { cat0: 'ertong', cat1: '', cat2: 'aiqing', cat3: '', cat4: '', cat5: '', cat6: '', cat7: '', sort: 'click/' }]);
  if (!r3.ok) fail('组合筛选失败: ' + JSON.stringify(r3));
  const req3 = harness.httpLog[0];
  if (req3.url.indexOf('/list/ertong-aiqing-/click/?page=1') < 0) {
    fail('组合筛选 URL 不符（空项跳过，- 连接）: ' + req3.url);
  }
  if (r3.data.mangas.length === 0) fail('真实 /list/ 页 #contList 解析不应为空');
  console.log('*** PASS(3/5): 组合筛选 → /list/ertong-aiqing-/click/?page=1 → ' +
    r3.data.mangas.length + ' 条（真实页 #contList 解析）');

  // ===== 4. 全默认（空 parts）→ /list/-/{sort}/?page=N（早前实测 200 形态） =====
  harness.httpLog.length = 0;
  const r4 = await harness.invoke('p200008', 'fetchSearchManga',
    [2, '', { cat0: '', sort: 'post/' }]);
  if (!r4.ok) fail('默认筛选失败: ' + JSON.stringify(r4));
  const req4 = harness.httpLog[0];
  if (req4.url.indexOf('/list/-/post/?page=2') < 0) {
    fail('全默认 URL 不符: ' + req4.url);
  }
  console.log('*** PASS(4/5): 全默认 → /list/-/post/?page=2');

  // ===== 5. 关键词 → /search/?keywords=&page=（分类无效） =====
  harness.httpLog.length = 0;
  const r5 = await harness.invoke('p200008', 'fetchSearchManga',
    [1, '海贼', { cat0: 'ertong', sort: 'click/' }]);
  if (!r5.ok) fail('关键词搜索失败: ' + JSON.stringify(r5));
  const req5 = harness.httpLog[0];
  if (req5.url.indexOf('/search/?keywords=' + encodeURIComponent('海贼')) < 0 || req5.url.indexOf('page=1') < 0) {
    fail('关键词 URL 不符: ' + req5.url);
  }
  console.log('*** PASS(5/5): 关键词 → /search/?keywords=海贼&page=1（分类无效）');

  // ===== 6. 独立 harness：/list/ 抓分类 404 → 降级为仅排序（分类抓取失败容错） =====
  const harness2 = makeHarness((url) => {
    if (url === 'https://www.90mh.cc/list/' || url.indexOf('/list/?') >= 0) return null; // 分类抓取 404 → 降级
    if (url.indexOf('/list/') >= 0) return { body: LIST };
    if (url.indexOf('/search/') >= 0) return { body: LIST };
    return null;
  });
  harness2.loadPlugin('p200009', 'jiuling.js');
  const defs3 = await harness2.invoke('p200009', 'fetchFilterList', []);
  if (!defs3.ok) fail('降级 fetchFilterList 失败: ' + JSON.stringify(defs3));
  if (defs3.data.length !== 1 || defs3.data[0].key !== 'sort' || defs3.data[0].def !== 'post/') {
    fail('降级后应仅剩排序 1 项: ' + JSON.stringify(defs3.data));
  }
  const r6 = await harness2.invoke('p200009', 'fetchSearchManga', [1, '', { sort: 'update/' }]);
  if (!r6.ok) fail('降级筛选失败: ' + JSON.stringify(r6));
  // 无 categoryCache → parts=[] → /list/-/update/（首个 /list/ 请求是 404 的分类抓取，取组合请求）
  const req6 = harness2.httpLog.find((r) => r.url.indexOf('/-/update/') >= 0);
  if (!req6 || req6.url.indexOf('/list/-/update/?page=1') < 0) {
    fail('降级组合 URL 不符: ' + (req6 ? req6.url : '(none)'));
  }
  console.log('*** PASS(6/6): /list/ 404 → 降级仅排序，组合 URL 仍正确（/list/-/update/?page=1）');

  console.log('\n*** ALL PASS: jiuling v2 筛选（动态8组/缓存/joinTo 组合/默认形态/关键词/降级容错）');
  process.exit(0);
})();
