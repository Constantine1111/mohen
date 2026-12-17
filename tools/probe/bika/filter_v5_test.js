/**
 * v0.9.3 筛选系统 v5 全链路验证：真实 runtime.html + 真实 bika.js v5 + 忠实 mock 桥。
 * 断言（对齐 .kt Picacomic.kt getSearchMangaList / Filters.kt）：
 *  1. fetchFilterList 静态返回 4 筛选器（排序/类型40/榜单/收藏列表）且零 HTTP 请求（无需登录）
 *  2. 应用筛选（空 q）→ GET comics?page&s=da&c=全彩（筛选走 Search listing）
 *  3. 收藏列表 checkbox → GET users/favourite?page=1&s=ld
 *  4. 榜单 D7 → GET comics/leaderboard?tt=D7&ct=VC（数组响应 hasNextPage=false）
 *  5. 有 q 搜索 → POST advanced-search {keyword,sort}（无 categories，对齐 PicaSearchPayload）
 *  6. popular 固定 s=dd（带 filters 调用也不受影响）
 */
const fs = require('fs');

const prefsDisk = {};
const httpLog = [];
const bridgeLogs = [];

function prefsGet(callId, pluginKey, key, defJson) {
  let def = '';
  try {
    const parsed = JSON.parse(defJson);
    if (typeof parsed === 'string' || typeof parsed === 'number' || typeof parsed === 'boolean') {
      def = parsed;
    }
  } catch (e) { def = ''; }
  const record = prefsDisk[pluginKey] || {};
  respond(callId, { ok: true, data: record[key] === undefined ? def : record[key] });
}

function prefsSet(callId, pluginKey, key, valueJson) {
  const parsed = JSON.parse(valueJson);
  if (!prefsDisk[pluginKey]) prefsDisk[pluginKey] = {};
  prefsDisk[pluginKey][key] = parsed;
  respond(callId, { ok: true, data: parsed });
}

function pagedComics(docs, page, pages) {
  return JSON.stringify({ code: 200, message: 'success', data: { comics: { page, pages, limit: 20, docs } } });
}

const DOCS = [
  { _id: 'a1', title: '全彩测试漫画', thumb: { fileServer: 'https://s1.example.com', path: 'a.jpg' }, categories: ['全彩'], tags: [] },
  { _id: 'a2', title: '普通漫画', thumb: { fileServer: 'https://s1.example.com', path: 'b.jpg' }, categories: ['搞笑'], tags: [] }
];

function execHttp(callId, method, url, body, headersJson, optsJson) {
  httpLog.push({ method, url, body, headers: JSON.parse(headersJson), opts: JSON.parse(optsJson || '{}') });
  let status = 200;
  let respBody = '{}';
  if (url === 'http://68.183.234.72/init') {
    respBody = JSON.stringify({ addresses: ['104.19.53.76'] });
  } else if (url.indexOf('auth/sign-in') >= 0) {
    respBody = JSON.stringify({ code: 200, message: 'success', data: { token: 'tok123' } });
  } else if (url.indexOf('comics/leaderboard') >= 0) {
    respBody = JSON.stringify({ code: 200, message: 'success', data: { comics: DOCS } });
  } else if (url.indexOf('users/favourite') >= 0) {
    respBody = pagedComics(DOCS, 1, 3);
  } else if (url.indexOf('comics/advanced-search') >= 0) {
    respBody = pagedComics([DOCS[0]], 1, 1);
  } else if (url.indexOf('comics?') >= 0) {
    respBody = pagedComics(DOCS, 1, 2);
  } else {
    status = 404;
    respBody = JSON.stringify({ code: 404, message: 'no mock' });
  }
  setImmediate(() => respond(callId, { ok: true, data: { status, body: respBody } }));
}

function respond(callId, payload) {
  setImmediate(() => window.__mohenHost.onHttpResult(callId, JSON.stringify(payload)));
}

const resultWaiters = {}; // runtime.html boot 时 bind+freeze；onResult 必须是固定 dispatcher
const mohenBridge = {
  httpGet: (callId, url, headersJson, optsJson) => execHttp(callId, 'GET', url, '', headersJson, optsJson),
  httpPost: (callId, url, body, headersJson, optsJson) => execHttp(callId, 'POST', url, body, headersJson, optsJson),
  prefsGet,
  prefsSet,
  onResult: (cid, payloadJson) => {
    const waiter = resultWaiters[cid];
    if (waiter) {
      delete resultWaiters[cid];
      waiter(JSON.parse(payloadJson));
    }
  },
  log: (msg) => bridgeLogs.push(String(msg)),
};

const html = fs.readFileSync('E:/HW/Mohen/entry/src/main/resources/rawfile/plugin/runtime.html', 'utf8');
const scriptMatch = html.match(/<script>([\s\S]*?)<\/script>/);
const window = { mohenBridge };
new Function('window', 'mohenBridge', scriptMatch[1])(window, mohenBridge);
if (!window.__mohenHost) throw new Error('runtime boot 失败');
console.log('== runtime booted ==');

const bikaCode = fs.readFileSync('E:/HW/Mohen/plugins-dist/bika.js', 'utf8');
window.__mohenHost.loadPlugin('p100207', bikaCode);
console.log('== bika v5 loaded ==');
prefsDisk['p100207'] = { username: 'u', password: 'p', imageQuality: 'original', channel: '2', blocklist: '' };

let invokeSeq = 0;
function invoke(method, argsJson) {
  invokeSeq += 1;
  const callId = 'c' + invokeSeq;
  return new Promise((res) => {
    resultWaiters[callId] = res;
    window.__mohenHost.invoke(callId, 'p100207', method, argsJson);
  });
}

function fail(msg) {
  console.log('\n*** FAIL: ' + msg);
  process.exit(1);
}

(async () => {
  // ===== 1. fetchFilterList 静态 4 筛选器 + 零 HTTP =====
  httpLog.length = 0;
  const defs = await invoke('fetchFilterList', '[]');
  if (!defs.ok) fail('fetchFilterList 失败: ' + JSON.stringify(defs).substring(0, 200));
  const list = defs.data;
  if (!Array.isArray(list) || list.length !== 4) fail('筛选器数量 != 4: ' + JSON.stringify(list).substring(0, 300));
  const [sortF, catF, rankF, favF] = list;
  if (sortF.type !== 'select' || sortF.key !== 'sort' || sortF.def !== 'dd' ||
      sortF.options.length !== 4 || sortF.options[0].value !== 'dd' || sortF.options[3].value !== 'vd') {
    fail('排序筛选器不符: ' + JSON.stringify(sortF));
  }
  if (catF.type !== 'select' || catF.key !== 'category' || catF.def !== '' ||
      catF.options[0].label !== '全部' || catF.options.length !== 41) {
    fail('类型筛选器不符（应 全部+40 硬编码）: options=' + catF.options.length);
  }
  if (rankF.type !== 'select' || rankF.key !== 'rank' || rankF.options.length !== 4 ||
      rankF.options[1].value !== 'H24' || rankF.options[3].value !== 'D30') {
    fail('榜单筛选器不符: ' + JSON.stringify(rankF));
  }
  if (favF.type !== 'checkbox' || favF.key !== 'favourite' || favF.def !== false) {
    fail('收藏列表筛选器不符: ' + JSON.stringify(favF));
  }
  if (httpLog.length !== 0) fail('fetchFilterList 不应发 HTTP 请求（v4 动态拉分类的坑），实际发了 ' + httpLog.length + ' 个');
  console.log('*** PASS(1/6): fetchFilterList 静态 4 筛选器（排序4/类型全部+40/榜单4/收藏checkbox），零 HTTP');

  // ===== 2. 应用筛选（空 q）→ comics?page&s=da&c=全彩 =====
  httpLog.length = 0;
  const r2 = await invoke('fetchSearchManga',
    '[1, "", {"sort":"da","category":"全彩","rank":"","favourite":false}]');
  if (!r2.ok) fail('筛选搜索失败: ' + JSON.stringify(r2).substring(0, 200));
  const req2 = httpLog.find((r) => r.url.indexOf('comics?') >= 0);
  if (!req2) fail('未发 comics? 请求: ' + httpLog.map((r) => r.url).join(', '));
  if (req2.url.indexOf('s=da') < 0 || req2.url.indexOf('c=%E5%85%A8%E5%BD%A9') < 0) {
    fail('筛选参数未拼上: ' + req2.url);
  }
  if (r2.data.mangas.length !== 2) fail('筛选搜索结果数不符');
  console.log('*** PASS(2/6): 应用筛选（空 q）→ GET ' + req2.url);

  // ===== 3. 收藏列表 checkbox → users/favourite?page&s=ld =====
  httpLog.length = 0;
  const r3 = await invoke('fetchSearchManga',
    '[1, "", {"sort":"ld","category":"","rank":"","favourite":true}]');
  if (!r3.ok) fail('收藏列表失败: ' + JSON.stringify(r3).substring(0, 200));
  const req3 = httpLog.find((r) => r.url.indexOf('users/favourite') >= 0);
  if (!req3) fail('未发 users/favourite: ' + httpLog.map((r) => r.url).join(', '));
  if (req3.url.indexOf('s=ld') < 0) fail('收藏列表排序未拼: ' + req3.url);
  if (r3.data.hasNextPage !== true) fail('收藏列表应可翻页（paged 1/3）');
  console.log('*** PASS(3/6): 收藏列表 checkbox → GET ' + req3.url + '（可翻页）');

  // ===== 4. 榜单 D7 → comics/leaderboard?tt=D7&ct=VC（单页） =====
  httpLog.length = 0;
  const r4 = await invoke('fetchSearchManga',
    '[1, "", {"sort":"dd","category":"","rank":"D7","favourite":false}]');
  if (!r4.ok) fail('榜单失败: ' + JSON.stringify(r4).substring(0, 200));
  const req4 = httpLog.find((r) => r.url.indexOf('comics/leaderboard') >= 0);
  if (!req4) fail('未发 leaderboard: ' + httpLog.map((r) => r.url).join(', '));
  if (req4.url.indexOf('tt=D7') < 0 || req4.url.indexOf('ct=VC') < 0) fail('榜单参数不符: ' + req4.url);
  if (r4.data.hasNextPage !== false) fail('榜单应为单页（hasNextPage=false）');
  if (r4.data.mangas.length !== 2) fail('榜单结果数不符（数组响应）');
  console.log('*** PASS(4/6): 榜单 D7 → GET ' + req4.url + '（单页 hasNextPage=false）');

  // ===== 5. 有 q 搜索 → advanced-search {keyword,sort} 无 categories =====
  httpLog.length = 0;
  const r5 = await invoke('fetchSearchManga',
    '[1, "海贼", {"sort":"vd","category":"全彩","rank":"","favourite":false}]');
  if (!r5.ok) fail('关键词搜索失败: ' + JSON.stringify(r5).substring(0, 200));
  const req5 = httpLog.find((r) => r.url.indexOf('advanced-search') >= 0);
  if (!req5) fail('未发 advanced-search: ' + httpLog.map((r) => r.url).join(', '));
  const body5 = JSON.parse(req5.body);
  if (body5.keyword !== '海贼' || body5.sort !== 'vd') fail('body 应只含 keyword+sort: ' + req5.body);
  if (body5.categories !== undefined) fail('body 不应含 categories（对齐 .kt PicaSearchPayload）: ' + req5.body);
  console.log('*** PASS(5/6): 关键词搜索 → POST body=' + req5.body + '（无 categories）');

  // ===== 6. popular 固定 s=dd（宿主不再传 filters，带了也不受影响） =====
  httpLog.length = 0;
  const r6 = await invoke('fetchPopularManga', '[1, {"sort":"vd","category":"全彩"}]');
  if (!r6.ok) fail('popular 失败: ' + JSON.stringify(r6).substring(0, 200));
  const req6 = httpLog.find((r) => r.url.indexOf('comics?') >= 0);
  if (!req6) fail('未发 comics? 请求: ' + httpLog.map((r) => r.url).join(', '));
  if (req6.url.indexOf('s=dd') < 0) fail('popular 应固定 s=dd: ' + req6.url);
  if (req6.url.indexOf('c=') >= 0) fail('popular 不应带分类筛选: ' + req6.url);
  console.log('*** PASS(6/6): popular 固定 s=dd 不受 filters 影响 → GET ' + req6.url);

  console.log('\n*** ALL PASS: v5 筛选系统全链路（静态声明/收藏/榜单/筛选搜索/关键词/popular 固定）正确');
  process.exit(0);
})();
