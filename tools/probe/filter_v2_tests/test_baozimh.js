/** baozimh v1 桥测试（GoDa 架构全链：列表/分类/搜索/详情/章节API/解码页图） */
const { createHarness, fail, findReq, fixture } = require('./harness');

const HOTS = fixture('bzorg_hots.html');        // 真实 /hots/page/1（18 卡 + 37 分类 + 下一页）
const JP = fixture('bzorg_jp.html');            // 真实 /manga-genre/jp/page/1（18 卡，减法累述首）
const SEARCH = fixture('bzorg_search.html');    // 真实 /s/海贼?page=1（16 卡，海贼王yellow 首，无下一页）
const MANGA_P1 = fixture('bzorg_manga_p1.html');// 真实 /manga/page/1（18 卡 全部）
const DETAIL = fixture('bzorg_detail.html');    // 真实 /manga/wuliandianfeng-pikapi（data-mid=12）
const CHAPTERS = fixture('bzorg_chapters.json');// 真实 API chapters（3875 章，order 升序）
const PAGES = fixture('bzorg_pages.json');      // 真实 API getinfo（J7r…nQ 混淆，75 图）

const BASE = 'https://baozimh.org';
const API = 'https://api-get-v3.mgsearcher.com';

function makeHarness(routes) {
  return createHarness(routes);
}

(async () => {
  const harness = makeHarness((url) => {
    if (url === `${BASE}/hots/page/1`) return { body: HOTS };
    if (url === `${BASE}/newss/page/1`) return { body: HOTS };
    if (url === `${BASE}/manga-genre/jp/page/1`) return { body: JP };
    if (url === `${BASE}/manga/page/1`) return { body: MANGA_P1 };
    if (url.indexOf(`${BASE}/s/`) === 0) return { body: SEARCH };
    if (url === `${BASE}/manga/wuliandianfeng-pikapi`) return { body: DETAIL };
    if (url.indexOf(`${API}/api/manga/get?mid=12&mode=all`) === 0) return { body: CHAPTERS };
    if (url.indexOf(`${API}/api/v2/chapter/getinfo?m=12&c=`) === 0) return { body: PAGES };
    return null;
  });

  harness.loadPlugin('p100104', 'baozimh.js');
  const meta = await harness.invoke('p100104', 'meta', []);
  if (!meta.ok || meta.data.id !== 100104 || meta.data.version !== 2) {
    fail('meta 不符: ' + JSON.stringify(meta.data));
  }
  console.log('== baozimh v1 loaded ==');

  // ===== 1. fetchPopularManga(1) → /hots/page/1 → 18 卡 + 下一页 =====
  harness.httpLog.length = 0;
  const r1 = await harness.invoke('p100104', 'fetchPopularManga', [1]);
  if (!r1.ok) fail('popular 失败: ' + JSON.stringify(r1));
  if (r1.data.mangas.length !== 18) fail('popular 应 18 条: ' + r1.data.mangas.length);
  const first = r1.data.mangas[0];
  if (first.url !== 'wuliandianfeng-pikapi' || first.title !== '武炼巅峰') {
    fail('首卡应 武炼巅峰/wuliandianfeng-pikapi: ' + JSON.stringify(first));
  }
  if (first.thumbnailUrl.indexOf('https://') !== 0) fail('封面应绝对 URL: ' + first.thumbnailUrl);
  if (r1.data.hasNextPage !== true) fail('hots p1 应有下一页');
  if (!findReq(harness.httpLog, '/hots/page/1')) fail('应请求 /hots/page/1');
  console.log('*** PASS(1/8): popular → /hots/page/1 → 18 条（武炼巅峰 首）+ hasNextPage');

  // ===== 2. fetchLatestUpdates(1) → /newss/page/1 =====
  harness.httpLog.length = 0;
  const r2 = await harness.invoke('p100104', 'fetchLatestUpdates', [1]);
  if (!r2.ok || r2.data.mangas.length !== 18) fail('latest 失败: ' + JSON.stringify(r2));
  if (!findReq(harness.httpLog, '/newss/page/1')) fail('应请求 /newss/page/1');
  console.log('*** PASS(2/8): latest → /newss/page/1');

  // ===== 3. fetchFilterList → hots 页 37 分类（动态 + 缓存） =====
  const defs = await harness.invoke('p100104', 'fetchFilterList', []);
  if (!defs.ok) fail('fetchFilterList 失败: ' + JSON.stringify(defs));
  if (defs.data.length !== 2 || defs.data[0].type !== 'header' ||
      defs.data[1].key !== 'cat' || defs.data[1].type !== 'select') {
    fail('筛选器应 header+select(cat): ' + JSON.stringify(defs.data));
  }
  const cat = defs.data[1];
  if (cat.options.length !== 37) fail('分类应 37 项: ' + cat.options.length);
  if (cat.def !== '/manga' || cat.options[0].label !== '全部') {
    fail('默认应 全部(/manga): ' + JSON.stringify(cat.options[0]));
  }
  const jpOpt = cat.options.find((o) => o.value === '/manga-genre/jp');
  if (!jpOpt || jpOpt.label !== '日漫') fail('应有 日漫(/manga-genre/jp): ' + JSON.stringify(jpOpt));
  harness.httpLog.length = 0;
  const defs2 = await harness.invoke('p100104', 'fetchFilterList', []);
  if (!defs2.ok || defs2.data.length !== 2) fail('缓存筛选失败');
  if (harness.httpLog.length !== 0) fail('分类应缓存零 HTTP');
  console.log('*** PASS(3/8): fetchFilterList → 37 分类（日漫=/manga-genre/jp）+ 缓存');

  // ===== 4. 关键词搜索 → /s/{q}?page= =====
  harness.httpLog.length = 0;
  const r4 = await harness.invoke('p100104', 'fetchSearchManga', [1, '海贼', {}]);
  if (!r4.ok) fail('搜索失败: ' + JSON.stringify(r4));
  if (findReq(harness.httpLog, '/s/' + encodeURIComponent('海贼') + '?page=1') === undefined) {
    fail('搜索 URL 不符: ' + harness.httpLog.map((r) => r.url).join(', '));
  }
  if (r4.data.mangas.length !== 16 || r4.data.mangas[0].title !== '海贼王yellow') {
    fail('搜索结果应 16 条海贼王yellow 首: ' + r4.data.mangas.length + '/' + r4.data.mangas[0].title);
  }
  if (r4.data.hasNextPage !== false) fail('搜索页无下一页应 false');
  console.log('*** PASS(4/8): 搜索 → /s/海贼?page=1 → 16 条');

  // ===== 5. 空关键词分类筛选 → {cat}/page/N（日漫 → /manga-genre/jp/page/1） =====
  harness.httpLog.length = 0;
  const r5 = await harness.invoke('p100104', 'fetchSearchManga', [1, '', { cat: '/manga-genre/jp' }]);
  if (!r5.ok) fail('分类筛选失败: ' + JSON.stringify(r5));
  if (!findReq(harness.httpLog, '/manga-genre/jp/page/1')) {
    fail('分类筛选 URL 不符: ' + harness.httpLog.map((r) => r.url).join(', '));
  }
  if (r5.data.mangas[0].title !== '减法累述') fail('日漫首卡应 减法累述: ' + r5.data.mangas[0].title);
  console.log('*** PASS(5/8): 分类筛选 → /manga-genre/jp/page/1 → 日漫列表');

  // ===== 6. 详情 → /manga/{slug}（标题/状态/作者/标签/封面/data-mid） =====
  harness.httpLog.length = 0;
  const r6 = await harness.invoke('p100104', 'fetchMangaDetails',
    [{ url: 'wuliandianfeng-pikapi', title: '武炼巅峰' }]);
  if (!r6.ok) fail('详情失败: ' + JSON.stringify(r6));
  const d = r6.data;
  if (d.title !== '武炼巅峰' || d.status !== 1) fail('详情标题/状态不符: ' + d.title + '/' + d.status);
  if (d.author.indexOf('噼咔噼') < 0) fail('作者应含噼咔噼: ' + d.author);
  if (d.genre.indexOf('古风') < 0 || d.genre.indexOf('热血') < 0) {
    fail('标签应含 古风/热血: ' + JSON.stringify(d.genre));
  }
  if (d.description.indexOf('武之巅峰') < 0) fail('简介不符: ' + d.description.substring(0, 50));
  if (d.thumbnailUrl.indexOf('https://c-nc-1.6wm.top/') !== 0) fail('封面应 CDN 绝对 URL');
  console.log('*** PASS(6/8): 详情 → 武炼巅峰/連載中/噼咔噼/标签 3');

  // ===== 7. 章节 → API JSON 3875 章反转为新→旧 =====
  harness.httpLog.length = 0;
  const r7 = await harness.invoke('p100104', 'fetchChapterList',
    [{ url: 'wuliandianfeng-pikapi' }]);
  if (!r7.ok) fail('章节失败: ' + JSON.stringify(r7));
  if (r7.data.length !== 3875) fail('章节应 3875: ' + r7.data.length);
  const apiDto = JSON.parse(CHAPTERS);
  const lastFixed = apiDto.data.chapters[apiDto.data.chapters.length - 1];
  if (r7.data[0].name !== lastFixed.attributes.title) {
    fail('首章应为 API 末项(最新): ' + r7.data[0].name + ' vs ' + lastFixed.attributes.title);
  }
  if (r7.data[0].url !== '12/' + lastFixed.id) fail('章节 url 应 mid/cid: ' + r7.data[0].url);
  if (!findReq(harness.httpLog, '/api/manga/get?mid=12&mode=all')) fail('应请求章节 API');
  console.log('*** PASS(7/8): 章节 → API 3875 章反转（首=' + r7.data[0].name + '）');

  // ===== 8. 页图 → API getinfo 混淆解码 75 页 =====
  harness.httpLog.length = 0;
  const r8 = await harness.invoke('p100104', 'fetchPageList', [{ url: '12/1781093', name: 'x' }]);
  if (!r8.ok) fail('页图失败: ' + JSON.stringify(r8));
  if (r8.data.length !== 75) fail('页图应 75: ' + r8.data.length);
  if (r8.data[0].imageUrl.indexOf('https://c-nd2-1.6wm.top/hp/wuliandianfeng/3877/1_') !== 0) {
    fail('首图 URL 不符: ' + r8.data[0].imageUrl);
  }
  if (r8.data[74].imageUrl.indexOf('75_') < 0) fail('末图应 75_: ' + r8.data[74].imageUrl);
  console.log('*** PASS(8/8): 页图 → J7r…nQ 解码 75 图（CDN 前缀 + webp）');

  console.log('\n*** ALL PASS: baozimh v1（hots/newss/37 分类/搜索/日漫筛选/详情/3875 章/解码 75 图）');
  process.exit(0);
})();
