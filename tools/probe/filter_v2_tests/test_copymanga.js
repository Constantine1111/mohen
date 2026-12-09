/** copymanga v2 筛选桥测试（.kt Filters.kt：Header + Sort 展平4 + Theme 21） */
const { createHarness, fail, findReq } = require('./harness');

const COMIC = { path_word: 'c1', name: '测试漫画', cover: 'https://img.example/a.jpg', author: [], status: { display: '连载中' } };

const harness = createHarness((url) => {
  if (url.indexOf('/api/v3/comics?') >= 0) {
    return { body: JSON.stringify({ code: 200, results: { list: [COMIC, COMIC, Object.assign({}, COMIC, { path_word: 'c2' })], total: 3 } }) };
  }  if (url.indexOf('/api/v3/search/comic?') >= 0) {
    return { body: JSON.stringify({ code: 200, results: { list: [COMIC], total: 1 } }) };
  }
  return null;
});

(async () => {
  harness.loadPlugin('p200003', 'copymanga.js');
  const meta = await harness.invoke('p200003', 'meta', []);
  if (!meta.ok || meta.data.version !== 2) fail('meta.version != 2');
  console.log('== copymanga v2 loaded ==');

  // ===== 1. fetchFilterList 静态 3 筛选器 + 零 HTTP =====
  harness.httpLog.length = 0;
  const defs = await harness.invoke('p200003', 'fetchFilterList', []);
  if (!defs.ok) fail('fetchFilterList 失败: ' + JSON.stringify(defs));
  const list = defs.data;
  if (list.length !== 3) fail('筛选器数量 != 3: ' + list.length);
  const [head, sortF, themeF] = list;
  if (head.type !== 'header' || head.title !== '输入关键字搜索时，筛选不会生效') {
    fail('Header 不符: ' + JSON.stringify(head));
  }
  if (sortF.type !== 'select' || sortF.key !== 'sort' || sortF.def !== '-datetime_updated' ||
      sortF.options.length !== 4 || sortF.options[2].value !== '-popular' || sortF.options[3].value !== 'popular') {
    fail('排序筛选器不符（4 选项内嵌符号）: ' + JSON.stringify(sortF));
  }
  if (themeF.type !== 'select' || themeF.key !== 'theme' || themeF.def !== '' ||
      themeF.options.length !== 21 || themeF.options[0].label !== '全部' || themeF.options[20].value !== 'jiecao') {
    fail('题材筛选器不符（全部+20=21）: ' + JSON.stringify(themeF.options.length));
  }
  if (harness.httpLog.length !== 0) fail('fetchFilterList 不应发 HTTP');
  console.log('*** PASS(1/5): fetchFilterList 静态 3 筛选器（Header/排序4内嵌符号/题材21），零 HTTP');

  // ===== 2. 空关键词 + 筛选 → /api/v3/comics?ordering&theme&limit&offset =====
  harness.httpLog.length = 0;
  const r2 = await harness.invoke('p200003', 'fetchSearchManga',
    [1, '', { sort: '-popular', theme: 'aiqing' }]);
  if (!r2.ok) fail('筛选浏览失败: ' + JSON.stringify(r2));
  const req2 = findReq(harness.httpLog, '/api/v3/comics?');
  if (!req2) fail('未请求 comics 端点: ' + harness.httpLog.map((r) => r.url).join(', '));
  if (req2.url.indexOf('ordering=-popular') < 0) fail('ordering 参数不符: ' + req2.url);
  if (req2.url.indexOf('theme=aiqing') < 0) fail('theme 参数不符: ' + req2.url);
  if (req2.url.indexOf('limit=21') < 0 || req2.url.indexOf('offset=0') < 0) fail('分页参数不符: ' + req2.url);
  if (r2.data.mangas.length !== 3) fail('结果数不符');
  console.log('*** PASS(2/5): 筛选浏览 → GET ' + req2.url.replace('https://mapi.copy2000.site', ''));

  // ===== 3. 默认筛选 → ordering=-datetime_updated，theme 为空不传参 =====
  harness.httpLog.length = 0;
  const r3 = await harness.invoke('p200003', 'fetchSearchManga', [1, '', {}]);
  if (!r3.ok) fail('默认筛选失败: ' + JSON.stringify(r3));
  const req3 = findReq(harness.httpLog, '/api/v3/comics?');
  if (req3.url.indexOf('ordering=-datetime_updated') < 0) fail('默认 ordering 不符: ' + req3.url);
  if (req3.url.indexOf('theme=') >= 0) fail('theme 为空不应传参: ' + req3.url);
  console.log('*** PASS(3/5): 默认 ordering=-datetime_updated，theme 空不传参');

  // ===== 4. 翻页 offset =====
  harness.httpLog.length = 0;
  const r4 = await harness.invoke('p200003', 'fetchSearchManga', [2, '', { sort: 'popular', theme: '' }]);
  if (!r4.ok) fail('翻页失败');
  const req4 = findReq(harness.httpLog, '/api/v3/comics?');
  if (req4.url.indexOf('offset=21') < 0) fail('page=2 应 offset=21: ' + req4.url);
  if (req4.url.indexOf('ordering=popular') < 0) fail('ordering 应带正符号: ' + req4.url);
  console.log('*** PASS(4/5): page=2 → offset=21，正序符号 ordering=popular');

  // ===== 5. 有关键词 → search/comic（筛选不生效，Header 同款） =====
  harness.httpLog.length = 0;
  const r5 = await harness.invoke('p200003', 'fetchSearchManga',
    [1, '海贼', { sort: '-popular', theme: 'aiqing' }]);
  if (!r5.ok) fail('关键词搜索失败: ' + JSON.stringify(r5));
  const req5 = findReq(harness.httpLog, '/api/v3/search/comic?');
  if (!req5) fail('未走搜索端点: ' + harness.httpLog.map((r) => r.url).join(', '));
  if (req5.url.indexOf('q=%E6%B5%B7%E8%B4%BC') < 0) fail('q 参数不符: ' + req5.url);
  if (req5.url.indexOf('platform=2') < 0) fail('platform=2 缺失: ' + req5.url);
  if (findReq(harness.httpLog, '/api/v3/comics?')) fail('关键词搜索不应走 comics 端点');
  console.log('*** PASS(5/5): 关键词 → search/comic?...&platform=2（筛选不生效）');

  console.log('\n*** ALL PASS: copymanga v2 筛选（静态声明/comics 端点/默认符号/翻页/关键词旁路）');
  process.exit(0);
})();
