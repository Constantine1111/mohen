/** guazi v2 筛选桥测试（.kt：Header + cid/city/audience/is_end/sort，keyword 与筛选共存） */
const { createHarness, fail } = require('./harness');

const LIST_HTML = '<html><body>' +
  '<article class="card"><h3><a href="/mh/101/">恋爱测试A</a></h3>' +
  '<a class="cover-wrap" href="/mh/101/"><img class="cover" src="/cover/a.jpg"></a></article>' +
  '<article class="card"><h3><a href="/mh/102/">恋爱测试B</a></h3>' +
  '<a class="cover-wrap" href="/mh/102/"><img class="cover" data-src="/cover/b.jpg"></a></article>' +
  '<nav class="pager"><a href="#">1</a><a href="#">2</a><a href="#">&gt;</a></nav>' +
  '</body></html>';

const harness = createHarness((url) => {
  if (url.indexOf('/category.php?') >= 0) return { body: LIST_HTML };
  return null;
});

(async () => {
  harness.loadPlugin('p100103', 'guazi.js');
  const meta = await harness.invoke('p100103', 'meta', []);
  if (!meta.ok || meta.data.version !== 2) fail('meta.version != 2');
  console.log('== guazi v2 loaded ==');

  // ===== 1. fetchFilterList 静态 6 筛选器 + 零 HTTP =====
  harness.httpLog.length = 0;
  const defs = await harness.invoke('p100103', 'fetchFilterList', []);
  if (!defs.ok) fail('fetchFilterList 失败: ' + JSON.stringify(defs));
  const list = defs.data;
  if (list.length !== 6) fail('筛选器数量 != 6（Header+5）: ' + list.length);
  const [head, genreF, regionF, audF, stF, sortF] = list;
  if (head.type !== 'header' || head.title !== '筛选条件（应用后需重新搜索）') fail('Header 不符: ' + JSON.stringify(head));
  if (genreF.key !== 'genre' || genreF.def !== '0' || genreF.options.length !== 24) {
    fail('分类筛选器不符（全部+23=24）: ' + genreF.options.length);
  }
  if (regionF.key !== 'region' || regionF.def !== '0' || regionF.options.length !== 6) {
    fail('地区筛选器不符（全部+5=6）: ' + regionF.options.length);
  }
  if (audF.key !== 'audience' || audF.def !== '0' || audF.options.length !== 3) {
    fail('受众筛选器不符（全部+2=3）: ' + audF.options.length);
  }
  if (stF.key !== 'status' || stF.def !== '0' || stF.options.length !== 3) {
    fail('进度筛选器不符（全部+2=3）: ' + JSON.stringify(stF));
  }
  if (sortF.key !== 'sort' || sortF.def !== 'hits' || sortF.options.length !== 4 ||
      sortF.options[0].value !== 'daily') {
    fail('排序筛选器不符（今日热门/人气/更新/评分）: ' + JSON.stringify(sortF));
  }
  if (harness.httpLog.length !== 0) fail('fetchFilterList 不应发 HTTP');
  console.log('*** PASS(1/4): fetchFilterList 静态 6 筛选器（Header/分类25/地区7/受众4/进度4/排序4），零 HTTP');

  // ===== 2. 全筛选组合 → category.php（'0' 全部项不传参） =====
  harness.httpLog.length = 0;
  const r2 = await harness.invoke('p100103', 'fetchSearchManga',
    [1, '', { genre: '9', region: '0', audience: '2', status: '1', sort: 'update' }]);
  if (!r2.ok) fail('筛选失败: ' + JSON.stringify(r2));
  const req2 = harness.httpLog[0];
  if (req2.url.indexOf('/category.php?') < 0) fail('应请求 category.php: ' + req2.url);
  if (req2.url.indexOf('sort=update') < 0) fail('sort 参数不符: ' + req2.url);
  if (req2.url.indexOf('cid=9') < 0) fail('cid 参数缺失: ' + req2.url);
  if (req2.url.indexOf('audience=2') < 0) fail('audience 参数缺失: ' + req2.url);
  if (req2.url.indexOf('is_end=1') < 0) fail('is_end 参数缺失: ' + req2.url);
  if (req2.url.indexOf('city=') >= 0) fail("region='0'（全部）不应传 city: " + req2.url);
  if (req2.url.indexOf('keyword=') >= 0) fail('空关键词不应传 keyword: ' + req2.url);
  if (req2.url.indexOf('page=1') < 0) fail('page 参数不符: ' + req2.url);
  if (r2.data.mangas.length !== 2) fail('解析结果不符: ' + r2.data.mangas.length);
  if (r2.data.mangas[0].url.indexOf('https://www.guazimanhua.com/mh/101/') < 0) {
    fail('条目绝对 URL 不符: ' + r2.data.mangas[0].url);
  }
  if (r2.data.hasNextPage !== true) fail("分页含 '>' 应 hasNextPage=true");
  console.log('*** PASS(2/4): 筛选组合 → /category.php?sort=update&cid=9&audience=2&is_end=1&page=1（0 不传参）');

  // ===== 3. keyword 与筛选共存（.kt 行为） =====
  harness.httpLog.length = 0;
  const r3 = await harness.invoke('p100103', 'fetchSearchManga',
    [1, '总裁', { genre: '5', region: '78', audience: '1', status: '2', sort: 'daily' }]);
  if (!r3.ok) fail('关键词+筛选失败: ' + JSON.stringify(r3));
  const req3 = harness.httpLog[0];
  if (req3.url.indexOf('keyword=' + encodeURIComponent('总裁')) < 0) fail('keyword 缺失: ' + req3.url);
  if (req3.url.indexOf('cid=5') < 0 || req3.url.indexOf('city=78') < 0 ||
      req3.url.indexOf('audience=1') < 0 || req3.url.indexOf('is_end=2') < 0) {
    fail('筛选参数与 keyword 应共存: ' + req3.url);
  }
  console.log('*** PASS(3/4): keyword 与筛选共存 → ' + req3.url.replace('https://www.guazimanhua.com', ''));

  // ===== 4. 默认筛选 → sort=hits + 全部 '0' 不传参 =====
  harness.httpLog.length = 0;
  const r4 = await harness.invoke('p100103', 'fetchSearchManga', [1, '', {}]);
  if (!r4.ok) fail('默认筛选失败: ' + JSON.stringify(r4));
  const req4 = harness.httpLog[0];
  if (req4.url.indexOf('sort=hits') < 0) fail('默认 sort=hits 缺失: ' + req4.url);
  for (const p of ['cid=', 'city=', 'audience=', 'is_end=']) {
    if (req4.url.indexOf(p) >= 0) fail('默认全部项不应传 ' + p + ': ' + req4.url);
  }
  console.log('*** PASS(4/4): 默认 → /category.php?sort=hits&page=1（筛选全 0 不传参）');

  console.log('\n*** ALL PASS: guazi v2 筛选（静态声明/组合参数/keyword 共存/默认值）');
  process.exit(0);
})();
