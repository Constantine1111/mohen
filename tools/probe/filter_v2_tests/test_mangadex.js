/** mangadex v2 筛选桥测试（.kt Filters.kt 务实子集） */
const { createHarness, fail, findReq } = require('./harness');

const ENTITIES = [
  { id: 'uuid-a', attributes: { title: { 'zh': '测试漫画A' } }, relationships: [{ type: 'cover_art', attributes: { fileName: 'a.jpg' } }] },
  { id: 'uuid-b', attributes: { title: { 'en': 'Test B' } }, relationships: [] }
];

const harness = createHarness((url) => {
  if (url.indexOf('/author?') >= 0) {
    return { body: JSON.stringify({ data: [
      { id: 'uuid-x', attributes: { name: 'one piece' } },
      { id: 'uuid-one', attributes: { name: 'ONE' } }
    ] }) };
  }
  if (url.indexOf('/manga?') >= 0) {
    return { body: JSON.stringify({ data: ENTITIES, total: 2 }) };
  }
  return null;
});

(async () => {
  harness.loadPlugin('p200002', 'mangadex.js');
  const meta = await harness.invoke('p200002', 'meta', []);
  if (!meta.ok || meta.data.version !== 2) fail('meta.version != 2: ' + JSON.stringify(meta));
  console.log('== mangadex v2 loaded ==');

  // ===== 1. fetchFilterList 静态 5 筛选器 + 零 HTTP =====
  harness.httpLog.length = 0;
  const defs = await harness.invoke('p200002', 'fetchFilterList', []);
  if (!defs.ok) fail('fetchFilterList 失败: ' + JSON.stringify(defs));
  const list = defs.data;
  if (!Array.isArray(list) || list.length !== 5) fail('筛选器数量 != 5: ' + list.length);
  const [authorF, hasChF, crF, stF, sortF] = list;
  if (authorF.type !== 'text' || authorF.key !== 'author' || authorF.def !== '' ||
      typeof authorF.hint !== 'string' || authorF.hint === '') {
    fail('作者 text 筛选器不符: ' + JSON.stringify(authorF));
  }
  if (hasChF.type !== 'checkbox' || hasChF.key !== 'hasChapters' || hasChF.def !== false) {
    fail('仅有可用章节 checkbox 不符: ' + JSON.stringify(hasChF));
  }
  if (crF.type !== 'select' || crF.key !== 'contentRating' || crF.def !== 'safe,suggestive' ||
      crF.options.length !== 3) {
    fail('内容分级筛选器不符: ' + JSON.stringify(crF));
  }
  if (stF.type !== 'select' || stF.key !== 'status' || stF.def !== '' || stF.options.length !== 5) {
    fail('连载状态筛选器不符: ' + JSON.stringify(stF));
  }
  if (sortF.type !== 'select' || sortF.key !== 'sort' || sortF.def !== 'relevance' ||
      sortF.options.length !== 8) {
    fail('排序筛选器不符: ' + JSON.stringify(sortF));
  }
  if (harness.httpLog.length !== 0) fail('fetchFilterList 不应发 HTTP，发了 ' + harness.httpLog.length);
  console.log('*** PASS(1/5): fetchFilterList 静态 5 筛选器（text/checkbox/select×3），零 HTTP');

  // ===== 2. 全筛选组合 → URL 参数逐项核对 =====
  harness.httpLog.length = 0;
  const r2 = await harness.invoke('p200002', 'fetchSearchManga',
    [1, 'one punch', {
      sort: 'followedCount', contentRating: 'safe,suggestive,erotica',
      status: 'ongoing', hasChapters: true, author: ''
    }]);
  if (!r2.ok) fail('筛选搜索失败: ' + JSON.stringify(r2));
  const u2 = harness.httpLog[0].url;
  if (u2.indexOf('order%5BfollowedCount%5D=desc') < 0 && u2.indexOf('order[followedCount]=desc') < 0) {
    fail('排序参数缺失: ' + u2);
  }
  if (u2.indexOf('title=one%20punch') < 0) fail('title 参数缺失: ' + u2);
  if (u2.indexOf('contentRating%5B%5D=safe') < 0 && u2.indexOf('contentRating[]=safe') < 0) fail('contentRating safe 缺失: ' + u2);
  if (u2.indexOf('contentRating%5B%5D=erotica') < 0 && u2.indexOf('contentRating[]=erotica') < 0) fail('contentRating erotica 缺失: ' + u2);
  if (u2.indexOf('status%5B%5D=ongoing') < 0 && u2.indexOf('status[]=ongoing') < 0) fail('status 参数缺失: ' + u2);
  if (u2.indexOf('hasAvailableChapters=true') < 0) fail('hasAvailableChapters 缺失: ' + u2);
  if (r2.data.mangas.length !== 2) fail('结果数不符');
  if (r2.data.hasNextPage !== false) fail('total=2 应 hasNextPage=false');
  console.log('*** PASS(2/5): 全筛选组合 URL 正确（order/title/contentRating×3/status/hasAvailableChapters）');

  // ===== 3. 作者筛选 → /author 解析 UUID（精确名优先）+ authorOrArtist =====
  harness.httpLog.length = 0;
  const r3 = await harness.invoke('p200002', 'fetchSearchManga',
    [1, '', { sort: 'relevance', author: 'ONE', contentRating: 'safe,suggestive', status: '', hasChapters: false }]);
  if (!r3.ok) fail('作者筛选失败: ' + JSON.stringify(r3));
  const authorReq = findReq(harness.httpLog, '/author?');
  if (!authorReq) fail('未请求 /author: ' + harness.httpLog.map((r) => r.url).join(', '));
  if (authorReq.url.indexOf('name=ONE') < 0) fail('author 查询参数不符: ' + authorReq.url);
  const mangaReq = findReq(harness.httpLog, '/manga?');
  if (mangaReq.url.indexOf('authorOrArtist=uuid-one') < 0) {
    fail('精确名 ONE 应解析为 uuid-one（非首个模糊结果 uuid-x）: ' + mangaReq.url);
  }
  console.log('*** PASS(3/5): 作者 ONE → /author?name=ONE → authorOrArtist=uuid-one（精确名优先）');

  // ===== 4. 作者 UUID 缓存（第二次不再请求 /author） =====
  harness.httpLog.length = 0;
  const r4 = await harness.invoke('p200002', 'fetchSearchManga',
    [2, '', { author: 'ONE', contentRating: 'safe,suggestive' }]);
  if (!r4.ok) fail('缓存作者失败: ' + JSON.stringify(r4));
  if (findReq(harness.httpLog, '/author?')) fail('作者应命中缓存，不应再请求 /author');
  const mangaReq4 = findReq(harness.httpLog, '/manga?');
  if (mangaReq4.url.indexOf('authorOrArtist=uuid-one') < 0) fail('缓存解析结果丢失: ' + mangaReq4.url);
  if (mangaReq4.url.indexOf('offset=20') < 0) fail('page=2 应 offset=20: ' + mangaReq4.url);
  console.log('*** PASS(4/5): 作者 UUID 缓存生效（复用，不再请求 /author），offset 翻页正确');

  // ===== 5. 无 filters 默认 → order[relevance]=desc =====
  harness.httpLog.length = 0;
  const r5 = await harness.invoke('p200002', 'fetchSearchManga', [1, 'solo', {}]);
  if (!r5.ok) fail('默认搜索失败: ' + JSON.stringify(r5));
  const u5 = harness.httpLog[0].url;
  if (u5.indexOf('order%5Brelevance%5D=desc') < 0 && u5.indexOf('order[relevance]=desc') < 0) {
    fail('默认排序应为 relevance: ' + u5);
  }
  if (u5.indexOf('title=solo') < 0) fail('title 缺失: ' + u5);
  console.log('*** PASS(5/5): 无筛选默认 order[relevance]=desc');

  console.log('\n*** ALL PASS: mangadex v2 筛选（静态声明/URL 组合/作者解析+缓存/默认值）');
  process.exit(0);
})();
