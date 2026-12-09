/** dogemanga v1 桥测试（漫画狗全链：_search JSON 卡片/游标翻页/偏移搜索/详情/章节/正文图） */
const { createHarness, fail, findReq, fixture } = require('./harness');

const SEARCH_JSON = fixture('doge_search.json'); // 真实 /_search（24 卡含 1 空占位，next 游标）
const DETAIL = fixture('doge_detail.html');      // 真实 /m/gt9rgUMw?l=en（海賊王 1598 章）
const PAGE = fixture('doge_page.html');          // 真实 /p/PSRPw3Hi（15 图）

const BASE = 'https://dogemanga.com';

function makeHarness(routes) {
  return createHarness(routes);
}

(async () => {
  const harness = makeHarness((url) => {
    if (url === `${BASE}/_search`) return { body: SEARCH_JSON };
    if (url.indexOf(`${BASE}/_search?p=`) === 0) return { body: SEARCH_JSON };
    if (url.indexOf(`${BASE}/_search?s=1`) === 0) return { body: SEARCH_JSON };
    if (url.indexOf(`${BASE}/_search?q=`) === 0) return { body: SEARCH_JSON };
    if (url.indexOf(`${BASE}/m/gt9rgUMw?l=en`) === 0) return { body: DETAIL };
    if (url.indexOf(`${BASE}/p/PSRPw3Hi`) === 0) return { body: PAGE };
    return null;
  });

  harness.loadPlugin('p100105', 'dogemanga.js');
  const meta = await harness.invoke('p100105', 'meta', []);
  if (!meta.ok || meta.data.id !== 100105 || meta.data.version !== 1) {
    fail('meta 不符: ' + JSON.stringify(meta.data));
  }
  console.log('== dogemanga v1 loaded ==');

  // ===== 1. fetchPopularManga(1) → /_search JSON → 23 有效卡（24 卡 - 空占位）+ next =====
  harness.httpLog.length = 0;
  const r1 = await harness.invoke('p100105', 'fetchPopularManga', [1]);
  if (!r1.ok) fail('popular 失败: ' + JSON.stringify(r1));
  if (r1.data.mangas.length !== 23) fail('popular 应 23 有效卡: ' + r1.data.mangas.length);
  const valid = r1.data.mangas.filter((m) => m.url && m.title);
  if (valid.length !== 23) fail('全部卡片应有 url+title: ' + valid.length);
  if (r1.data.mangas[0].url !== 'gt9rgUMw' || r1.data.mangas[0].title !== '海賊王') {
    fail('首卡应 海賊王/gt9rgUMw: ' + JSON.stringify(r1.data.mangas[0]));
  }
  if (r1.data.hasNextPage !== true) fail('有 next 游标应 hasNextPage=true');
  if (!findReq(harness.httpLog, '/_search')) fail('应请求 /_search');
  console.log('*** PASS(1/6): popular → /_search → 23 卡（海賊王 首，空占位已滤）');

  // ===== 2. 游标翻页：fetchPopularManga(2) → 用缓存的 next URL =====
  harness.httpLog.length = 0;
  const r2 = await harness.invoke('p100105', 'fetchPopularManga', [2]);
  if (!r2.ok) fail('popular p2 失败: ' + JSON.stringify(r2));
  if (!findReq(harness.httpLog, '_search?p=WQRVtUQ_')) {
    fail('p2 应走游标 next URL: ' + harness.httpLog.map((r) => r.url).join(', '));
  }
  if (r2.data.mangas.length !== 23) fail('p2 应 23 卡: ' + r2.data.mangas.length);
  console.log('*** PASS(2/6): 游标翻页 → p2 走 next 游标（_search?p=WQRVtUQ_）');

  // ===== 3. latest → /_search?s=1（独立游标域） =====
  harness.httpLog.length = 0;
  const r3 = await harness.invoke('p100105', 'fetchLatestUpdates', [1]);
  if (!r3.ok) fail('latest 失败: ' + JSON.stringify(r3));
  if (!findReq(harness.httpLog, '_search?s=1')) {
    fail('latest 应 /_search?s=1: ' + harness.httpLog.map((r) => r.url).join(', '));
  }
  console.log('*** PASS(3/6): latest → /_search?s=1（独立游标域）');

  // ===== 4. 搜索 → /_search?q=&o=偏移（23<24 → hasNextPage=false 收敛） =====
  harness.httpLog.length = 0;
  const r4 = await harness.invoke('p100105', 'fetchSearchManga', [1, '海贼', {}]);
  if (!r4.ok) fail('搜索失败: ' + JSON.stringify(r4));
  if (!findReq(harness.httpLog, '_search?q=' + encodeURIComponent('海贼'))) {
    fail('搜索 URL 不符: ' + harness.httpLog.map((r) => r.url).join(', '));
  }
  if (r4.data.hasNextPage !== false) fail('23<24 条应 hasNextPage=false 收敛');
  const r4b = await harness.invoke('p100105', 'fetchSearchManga', [3, '海贼', {}]);
  if (!findReq(harness.httpLog, 'o=48')) fail('p3 偏移应 o=48: ' + JSON.stringify(harness.httpLog));
  console.log('*** PASS(4/6): 搜索 → q+o 偏移分页（p3 → o=48），条数收敛 hasNextPage');

  // ===== 5. 详情 → 海賊王/尾田榮一郎/連載中/1598 章（新→旧） =====
  harness.httpLog.length = 0;
  const r5 = await harness.invoke('p100105', 'fetchMangaDetails',
    [{ url: 'gt9rgUMw', title: '海賊王' }]);
  if (!r5.ok) fail('详情失败: ' + JSON.stringify(r5));
  if (r5.data.title !== '海賊王') fail('标题应 海賊王: ' + r5.data.title);
  if (r5.data.author.indexOf('尾田榮一郎') < 0) fail('作者应含尾田榮一郎: ' + r5.data.author);
  if (r5.data.description.indexOf('海盜王') < 0) fail('简介应含海盜王: ' + r5.data.description.substring(0, 40));
  if (r5.data.status !== 1) fail('海賊王应連載中(1): ' + r5.data.status);
  const r5c = await harness.invoke('p100105', 'fetchChapterList', [{ url: 'gt9rgUMw' }]);
  if (!r5c.ok) fail('章节失败: ' + JSON.stringify(r5c));
  // pane-all = issue(731) + tankobon(68) = 799（与 .kt select('#site-manga__tab-pane-all…') 一致）
  if (r5c.data.length !== 799) fail('章节应 799（pane-all 合并列表）: ' + r5c.data.length);
  if (r5c.data[0].name !== '第1201話 舒莉' || r5c.data[0].url !== 'PSRPw3Hi') {
    fail('首章应 第1201話 舒莉/PSRPw3Hi: ' + JSON.stringify(r5c.data[0]));
  }
  if (r5c.data[0].chapterNumber !== 1201) fail('chapterNumber 应 1201: ' + r5c.data[0].chapterNumber);
  if (r5c.data[798].name !== '1卷') fail('末章应 1卷: ' + r5c.data[798].name);
  console.log('*** PASS(5/6): 详情+章节 → 海賊王/尾田榮一郎/連載中/799 章（首=第1201話）');

  // ===== 6. 正文 → /p/{pid} → 15 图全量带回 =====
  harness.httpLog.length = 0;
  const r6 = await harness.invoke('p100105', 'fetchPageList', [{ url: 'PSRPw3Hi', name: '第1201話' }]);
  if (!r6.ok) fail('正文失败: ' + JSON.stringify(r6));
  if (r6.data.length !== 15) fail('正文应 15 页: ' + r6.data.length);
  if (r6.data[0].imageUrl !== 'https://dogemanga.com/images/pages/PSRPw3Hi.jpg') {
    fail('首图不符: ' + r6.data[0].imageUrl);
  }
  console.log('*** PASS(6/6): 正文 → /p/PSRPw3Hi → 15 页（首图 images/pages）');

  console.log('\n*** ALL PASS: dogemanga v1（JSON 卡片/空占位过滤/游标翻页/o 偏移/1598 章/15 图）');
  process.exit(0);
})();
