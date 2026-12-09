/** 探测漫画柜(www.manhuagui.com)：列表/详情/章节页图片解包链路，保存真实 fixture */
const fs = require('fs');
const path = require('path');
const FIX = 'C:/Users/11949/AppData/Local/Temp/deveco/probe';
const UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36';
const H = { 'User-Agent': UA, 'Accept-Language': 'zh-CN,zh;q=0.9,en-US;q=0.8,en;q=0.7' };
const BASE = 'https://www.manhuagui.com';

async function get(url, extra) {
  const r = await fetch(url, { headers: { ...H, ...(extra || {}) }, redirect: 'follow' });
  const body = await r.text();
  console.log(`[${r.status}] ${url} (${body.length} bytes)`);
  return { status: r.status, body };
}

(async () => {
  try {
    const list = await get(`${BASE}/list/view_p1.html`);
    fs.writeFileSync(path.join(FIX, 'mhgui_list.html'), list.body);
    // 提取第一部漫画 url
    const m = list.body.match(/<a[^>]+href="(\/comic\/\d+\/)"[^>]+title="([^"]+)"/);
    if (!m) { console.log('!! 列表未匹配到漫画链接'); process.exit(1); }
    console.log('first manga:', m[1], m[2]);

    const detail = await get(`${BASE}${m[1]}`);
    fs.writeFileSync(path.join(FIX, 'mhgui_detail.html'), detail.body);
    // 提取第一个章节链接
    const cm = detail.body.match(/href="(\/comic\/\d+\/\d+\.html)"/);
    if (!cm) { console.log('!! 详情未匹配到章节链接'); process.exit(1); }
    console.log('first chapter:', cm[1]);

    const ch = await get(`${BASE}${cm[1]}`, { Referer: m[1] });
    fs.writeFileSync(path.join(FIX, 'mhgui_chapter.html'), ch.body);
    // 打印 packed 代码片段特征
    const pm = ch.body.match(/window\["[^"]+"\]\(/);
    console.log('packed marker:', pm ? pm[0] : '(none)');
    const lm = ch.body.match(/['"]([0-9A-Za-z+/=]{40,})['"]\['[^']*'\]\('[^']*'\)/);
    console.log('lzstring packed content marker:', lm ? lm[0].substring(0, 80) : '(none)');

    // 搜索页
    const search = await get(`${BASE}/s/%E6%B5%B7%E8%B4%BC_p1.html`);
    fs.writeFileSync(path.join(FIX, 'mhgui_search.html'), search.body);
    console.log('\n*** manhuagui probe OK');
  } catch (e) {
    console.log('!! probe failed:', e.message);
    process.exit(1);
  }
})();
