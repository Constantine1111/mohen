/** kanman v2 筛选桥测试（.kt：SortFilter + Header + CategoryFilter；空q无分类=fetchBundle） */
const { createHarness, fail, findReq, fixture } = require('./harness');

const DATE_P1 = fixture('kanman_date_p1.json');   // orderby=date 第 1 页（非空）
const CLICK_P2 = fixture('kanman_click_p2.json'); // orderby=click 第 2 页（非空）
const SEARCH = fixture('kanman_search.json');     // search_key 非空页
const EMPTY = JSON.stringify({ code: 1, data: { data: [] } });

const harness = createHarness((url) => {
  if (url.indexOf('/api/getsortlist/') < 0) return null;
  if (url.indexOf('search_key=') >= 0 && url.indexOf('search_key=&') < 0) {
    return { body: url.indexOf('page=1&') >= 0 || url.indexOf('page=1') === url.length - 6 ? SEARCH : EMPTY };
  }
  if (url.indexOf('orderby=date') >= 0) {
    return { body: url.indexOf('page=1&') >= 0 ? DATE_P1 : EMPTY };
  }
  if (url.indexOf('orderby=click') >= 0) {
    return { body: url.indexOf('page=1&') >= 0 ? CLICK_P2 : EMPTY };
  }
  return { body: EMPTY };
});

(async () => {
  harness.loadPlugin('p200007', 'kanman.js');
  const meta = await harness.invoke('p200007', 'meta', []);
  if (!meta.ok || meta.data.version !== 2) fail('meta.version != 2');
  console.log('== kanman v2 loaded ==');

  // ===== 1. fetchFilterList 静态 3 筛选器 + 零 HTTP =====
  harness.httpLog.length = 0;
  const defs = await harness.invoke('p200007', 'fetchFilterList', []);
  if (!defs.ok) fail('fetchFilterList 失败: ' + JSON.stringify(defs));
  const list = defs.data;
  if (list.length !== 3) fail('筛选器数量 != 3: ' + list.length);
  const [sortF, head, catF] = list;
  if (sortF.type !== 'select' || sortF.key !== 'sort' || sortF.def !== 'click' ||
      sortF.options.length !== 3 || sortF.options[0].value !== 'click') {
    fail('排序筛选器不符: ' + JSON.stringify(sortF));
  }
  if (head.type !== 'header' || head.title !== '搜索时忽略分类') fail('Header 不符: ' + JSON.stringify(head));
  if (catF.type !== 'select' || catF.key !== 'category' || catF.def !== '' ||
      catF.options.length !== 27 || catF.options[0].label !== '全部' || catF.options[1].value !== 'rexue') {
    fail('分类筛选器不符（全部+26=27）: ' + catF.options.length);
  }
  if (harness.httpLog.length !== 0) fail('fetchFilterList 不应发 HTTP');
  console.log('*** PASS(1/4): fetchFilterList 静态 3 筛选器（排序3/Header/分类全部+27），零 HTTP');

  // ===== 2. 空关键词无分类 → fetchBundle（4 API 页捆 1 app 页） =====
  harness.httpLog.length = 0;
  const r2 = await harness.invoke('p200007', 'fetchSearchManga',
    [1, '', { sort: 'date', category: '' }]);
  if (!r2.ok) fail('bundle 失败: ' + JSON.stringify(r2));
  const reqs2 = harness.httpLog.filter((r) => r.url.indexOf('orderby=date') >= 0);
  if (reqs2.length !== 4) fail('bundle 应请求 4 个 API 页，实际 ' + reqs2.length);
  if (reqs2[0].url.indexOf('page=1&size=48') < 0) fail('首 API 页参数不符: ' + reqs2[0].url);
  if (r2.data.mangas.length === 0) fail('bundle 结果不应为空（date_p1 非空 fixture）');
  if (r2.data.hasNextPage !== true) fail('非空捆应 hasNextPage=true');
  console.log('*** PASS(2/4): 空 q 无分类 → fetchBundle(date)：4 API 页（page=1..4&size=48）→ ' +
    r2.data.mangas.length + ' 条');

  // ===== 3. 分类筛选 → comic_sort 参数 + 逐页拉全首空即止 =====
  harness.httpLog.length = 0;
  const r3 = await harness.invoke('p200007', 'fetchSearchManga',
    [1, '', { sort: 'click', category: 'rexue' }]);
  if (!r3.ok) fail('分类筛选失败: ' + JSON.stringify(r3));
  const reqs3 = harness.httpLog.filter((r) => r.url.indexOf('orderby=click') >= 0);
  if (reqs3.length !== 2) fail('应拉 2 页（p1 非空 + p2 空停），实际 ' + reqs3.length);
  if (reqs3[0].url.indexOf('comic_sort=rexue') < 0) fail('comic_sort 参数缺失: ' + reqs3[0].url);
  if (reqs3[0].url.indexOf('search_key=&') < 0) fail('search_key 应为空: ' + reqs3[0].url);
  if (r3.data.mangas.length === 0) fail('分类结果不应为空');
  if (r3.data.hasNextPage !== false) fail('拉全后应 hasNextPage=false');
  console.log('*** PASS(3/4): 分类 rexue → comic_sort=rexue 拉全（2 页，p2 空停）→ ' +
    r3.data.mangas.length + ' 条');

  // ===== 4. 关键词搜索忽略分类（Header 语义） =====
  harness.httpLog.length = 0;
  const r4 = await harness.invoke('p200007', 'fetchSearchManga',
    [1, '斗破', { sort: 'click', category: 'rexue' }]);
  if (!r4.ok) fail('关键词搜索失败: ' + JSON.stringify(r4));
  const reqs4 = harness.httpLog.filter((r) => r.url.indexOf('getsortlist') >= 0);
  if (reqs4.length !== 2) fail('关键词应拉全 2 页（p1 命中 + p2 空停），实际 ' + reqs4.length);
  if (reqs4[0].url.indexOf('search_key=' + encodeURIComponent('斗破')) < 0) {
    fail('search_key 参数不符: ' + reqs4[0].url);
  }
  if (reqs4[0].url.indexOf('comic_sort=') >= 0) fail('关键词搜索应忽略分类（无 comic_sort）: ' + reqs4[0].url);
  console.log('*** PASS(4/4): 关键词 → search_key=斗破 拉全，忽略分类（无 comic_sort）');

  console.log('\n*** ALL PASS: kanman v2 筛选（静态声明/bundle 捆页/comic_sort 拉全/关键词忽略分类）');
  process.exit(0);
})();
