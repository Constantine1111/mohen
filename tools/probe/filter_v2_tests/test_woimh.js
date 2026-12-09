/** woimh v2 筛选桥测试（.kt：Header + TagFilter + AreaFilter + StatusFilter） */
const { createHarness, fail, findReq, fixture } = require('./harness');

const BOOKLIST = fixture('woimh_booklist.html'); // 真实 /booklist 页（div.mh-item）
const SEARCH = fixture('woimh_search.html');

const harness = createHarness((url) => {
  if (url.indexOf('/booklist?') >= 0) return { body: BOOKLIST };
  if (url.indexOf('/search?keyword=') >= 0) return { body: SEARCH };
  return null;
});

(async () => {
  harness.loadPlugin('p200005', 'woimh.js');
  const meta = await harness.invoke('p200005', 'meta', []);
  if (!meta.ok || meta.data.version !== 2) fail('meta.version != 2');
  console.log('== woimh v2 loaded ==');

  // ===== 1. fetchFilterList 静态 4 筛选器 + 零 HTTP =====
  harness.httpLog.length = 0;
  const defs = await harness.invoke('p200005', 'fetchFilterList', []);
  if (!defs.ok) fail('fetchFilterList 失败: ' + JSON.stringify(defs));
  const list = defs.data;
  if (list.length !== 4) fail('筛选器数量 != 4: ' + list.length);
  const [head, tagF, areaF, stF] = list;
  if (head.type !== 'header' || head.title !== '关键词搜索时不使用筛选') fail('Header 不符: ' + JSON.stringify(head));
  if (tagF.type !== 'select' || tagF.key !== 'tag' || tagF.def !== '全部' || tagF.options.length !== 18) {
    fail('题材筛选器不符（18 标签）: ' + JSON.stringify(tagF.options.length));
  }
  if (areaF.type !== 'select' || areaF.key !== 'area' || areaF.def !== '-1' || areaF.options.length !== 7) {
    fail('地区筛选器不符（全部+6）: ' + JSON.stringify(areaF));
  }
  if (stF.type !== 'select' || stF.key !== 'status' || stF.def !== '-1' || stF.options.length !== 4) {
    fail('进度筛选器不符: ' + JSON.stringify(stF));
  }
  if (harness.httpLog.length !== 0) fail('fetchFilterList 不应发 HTTP');
  console.log('*** PASS(1/4): fetchFilterList 静态 4 筛选器（Header/题材18/地区7/进度4），零 HTTP');

  // ===== 2. 筛选组合 → /booklist?tag&area&end&page（真实页解析） =====
  harness.httpLog.length = 0;
  const r2 = await harness.invoke('p200005', 'fetchSearchManga',
    [2, '', { tag: '恋爱', area: '1', status: '1' }]);
  if (!r2.ok) fail('筛选失败: ' + JSON.stringify(r2));
  const req2 = findReq(harness.httpLog, '/booklist?');
  if (!req2) fail('未请求 /booklist: ' + harness.httpLog.map((r) => r.url).join(', '));
  if (req2.url.indexOf('tag=' + encodeURIComponent('恋爱')) < 0) fail('tag 参数不符: ' + req2.url);
  if (req2.url.indexOf('area=1') < 0) fail('area 参数不符: ' + req2.url);
  if (req2.url.indexOf('end=1') < 0) fail('end 参数不符: ' + req2.url);
  if (req2.url.indexOf('page=2') < 0) fail('page 参数不符: ' + req2.url);
  if (req2.url.indexOf('last=') >= 0) fail('status=1 不应带 last: ' + req2.url);
  if (r2.data.mangas.length === 0) fail('真实 booklist 页解析结果不应为空');
  console.log('*** PASS(2/4): 筛选组合 → GET ' + req2.url.replace('https://www.woimh.com', '') +
    ' → ' + r2.data.mangas.length + ' 条（真实页解析）');

  // ===== 3. 进度=最新 → end=-1&last=1（.kt last 语义） =====
  harness.httpLog.length = 0;
  const r3 = await harness.invoke('p200005', 'fetchSearchManga',
    [1, '', { tag: '全部', area: '-1', status: 'last' }]);
  if (!r3.ok) fail('最新进度失败: ' + JSON.stringify(r3));
  const req3 = findReq(harness.httpLog, '/booklist?');
  if (req3.url.indexOf('end=-1') < 0 || req3.url.indexOf('last=1') < 0) {
    fail('status=last 应为 end=-1&last=1: ' + req3.url);
  }
  if (req3.url.indexOf('tag=' + encodeURIComponent('全部')) < 0) fail('默认 tag 应为 全部: ' + req3.url);
  console.log('*** PASS(3/4): 进度=最新 → end=-1&last=1（.kt 语义）');

  // ===== 4. 关键词 → /search?keyword=（筛选不用，Header 语义） =====
  harness.httpLog.length = 0;
  const r4 = await harness.invoke('p200005', 'fetchSearchManga',
    [1, '海贼', { tag: '恋爱', area: '1', status: '1' }]);
  if (!r4.ok) fail('关键词搜索失败: ' + JSON.stringify(r4));
  const req4 = findReq(harness.httpLog, '/search?keyword=');
  if (!req4) fail('未请求 /search: ' + harness.httpLog.map((r) => r.url).join(', '));
  if (req4.url.indexOf('keyword=' + encodeURIComponent('海贼')) < 0) fail('keyword 参数不符: ' + req4.url);
  if (findReq(harness.httpLog, '/booklist?')) fail('关键词搜索不应走 /booklist');
  if (r4.data.hasNextPage !== false) fail('关键词搜索应为单页');
  console.log('*** PASS(4/4): 关键词 → /search?keyword=海贼 单页（筛选不用）');

  console.log('\n*** ALL PASS: woimh v2 筛选（静态声明/booklist 参数/last 语义/关键词旁路）');
  process.exit(0);
})();
