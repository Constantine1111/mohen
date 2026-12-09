/** mh1234 v2 筛选桥测试（.kt：动态题材 + StatusFilter + SortFilter；抓取失败降级） */
const { createHarness, fail, findReq, fixture } = require('./harness');

const TAGS = fixture('mh1234_tags.html'); // 真实 /category/ 页（a.filter-tag 107 个）

/** 最小列表页（article.comic-card 结构，含分页） */
const LIST_HTML = '<html><body>' +
  '<article class="comic-card"><a class="comic-card__link" href="/comic/123/">' +
  '<span class="comic-card__title">测试漫画A</span>' +
  '<img class="comic-card__image" data-src="/cover/a.jpg"></a></article>' +
  '<article class="comic-card"><a class="comic-card__link" href="/comic/456/">' +
  '<span class="comic-card__title">测试漫画B</span>' +
  '<img class="comic-card__image" src="/cover/b.jpg"></a></article>' +
  '<div class="pagination-wrapper"><a href="#">1</a><a href="#">下一页</a></div>' +
  '</body></html>';
const SEARCH_HTML = LIST_HTML.replace('comic/123/', 'comic/789/').replace('测试漫画A', '搜索结果C');

const harness = createHarness((url) => {
  if (url.indexOf('/search/') >= 0) return { body: SEARCH_HTML };
  if (url.endsWith('/category/') || url.indexOf('/category/?') >= 0) return { body: TAGS };
  if (url.indexOf('/category/') === 0 || url.indexOf('/category/') > 0) {
    return { body: LIST_HTML };
  }
  return null;
});

(async () => {
  harness.loadPlugin('p200004', 'mh1234.js');
  const meta = await harness.invoke('p200004', 'meta', []);
  if (!meta.ok || meta.data.version !== 2) fail('meta.version != 2');
  console.log('== mh1234 v2 loaded ==');

  // ===== 1. fetchFilterList 动态题材（GET /category/ 解析 a.filter-tag 107 个） =====
  harness.httpLog.length = 0;
  const defs = await harness.invoke('p200004', 'fetchFilterList', []);
  if (!defs.ok) fail('fetchFilterList 失败: ' + JSON.stringify(defs));
  const list = defs.data;
  if (list.length !== 3) fail('筛选器数量 != 3（题材+状态+排序）: ' + list.length);
  const [genreF, stF, sortF] = list;
  if (genreF.type !== 'select' || genreF.key !== 'genre' || genreF.options.length !== 101) {
    fail('题材筛选器应 101 项（全部+100，仅题材组）: ' + genreF.options.length);
  }
  if (genreF.options[0].label !== '全部' || genreF.options[0].value !== '0' || genreF.def !== '0') {
    fail('题材首项应 全部/0 且 def=0: ' + JSON.stringify(genreF.options[0]) + ' def=' + genreF.def);
  }
  if (stF.type !== 'select' || stF.key !== 'status' || stF.def !== '0' || stF.options.length !== 3) {
    fail('状态筛选器不符: ' + JSON.stringify(stF));
  }
  if (sortF.type !== 'select' || sortF.key !== 'sort' || sortF.def !== 'id' || sortF.options.length !== 3) {
    fail('排序筛选器不符: ' + JSON.stringify(sortF));
  }
  const catReq = findReq(harness.httpLog, '/category/');
  if (!catReq || harness.httpLog.length !== 1) fail('应恰好 1 个 /category/ 请求: ' + JSON.stringify(harness.httpLog.map((r) => r.url)));
  console.log('*** PASS(1/5): fetchFilterList 动态题材 → GET /category/ → 101 项（仅题材组，def=全部/0）+ 状态 + 排序');

  // ===== 2. 题材缓存（第二次零 HTTP） =====
  harness.httpLog.length = 0;
  const defs2 = await harness.invoke('p200004', 'fetchFilterList', []);
  if (!defs2.ok || defs2.data.length !== 3) fail('缓存 fetchFilterList 失败: ' + JSON.stringify(defs2));
  if (harness.httpLog.length !== 0) fail('题材应缓存，不应再发 HTTP');
  console.log('*** PASS(2/5): 题材缓存生效（第二次 fetchFilterList 零 HTTP）');

  // ===== 3. 筛选 → /category/tags/{题材}/finish/{状态}/order/{排序} =====
  harness.httpLog.length = 0;
  const r3 = await harness.invoke('p200004', 'fetchSearchManga',
    [1, '', { genre: 'aiqing', status: '1', sort: 'hits' }]);
  if (!r3.ok) fail('筛选失败: ' + JSON.stringify(r3));
  const req3 = harness.httpLog[0];
  if (req3.url.indexOf('/category/tags/aiqing/finish/1/order/hits') < 0) {
    fail('筛选 URL 不符: ' + req3.url);
  }
  if (r3.data.mangas.length !== 2) fail('列表解析结果不符: ' + r3.data.mangas.length);
  if (r3.data.mangas[0].url.indexOf('/comic/123/') < 0) fail('条目 URL 不符: ' + r3.data.mangas[0].url);
  if (r3.data.hasNextPage !== true) fail('分页含「下一页」应 hasNextPage=true');
  console.log('*** PASS(3/5): 筛选 → GET /category/tags/aiqing/finish/1/order/hits → 2 条');

  // ===== 4. 翻页 page>1 追加 /page/N =====
  harness.httpLog.length = 0;
  const r4 = await harness.invoke('p200004', 'fetchSearchManga',
    [2, '', { genre: '0', status: '0', sort: 'id' }]);
  if (!r4.ok) fail('翻页失败: ' + JSON.stringify(r4));
  if (harness.httpLog[0].url.indexOf('/category/tags/0/finish/0/order/id/page/2') < 0) {
    fail('page=2 URL 不符: ' + harness.httpLog[0].url);
  }
  console.log('*** PASS(4/5): page=2 → /category/tags/0/finish/0/order/id/page/2');

  // ===== 5. 关键词 → /search/{q}（筛选无效） =====
  harness.httpLog.length = 0;
  const r5 = await harness.invoke('p200004', 'fetchSearchManga',
    [1, '斗破', { genre: 'aiqing', status: '1', sort: 'hits' }]);
  if (!r5.ok) fail('关键词搜索失败: ' + JSON.stringify(r5));
  if (harness.httpLog[0].url.indexOf('/search/' + encodeURIComponent('斗破')) < 0) {
    fail('关键词 URL 不符: ' + harness.httpLog[0].url);
  }
  if (harness.httpLog[0].url.indexOf('tags/') >= 0) fail('关键词搜索不应带筛选段: ' + harness.httpLog[0].url);
  if (r5.data.mangas[0].url.indexOf('/comic/789/') < 0) fail('搜索页解析不符: ' + r5.data.mangas[0].url);
  console.log('*** PASS(5/5): 关键词 → /search/斗破（筛选无效）');

  console.log('\n*** ALL PASS: mh1234 v2 筛选（动态题材107/缓存/URL 段构造/翻页/关键词旁路）');
  process.exit(0);
})();
