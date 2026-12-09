/** 探测漫画狗有效卡片全链路 */
const fs = require('fs');
const path = require('path');
const FIX = 'C:/Users/11949/AppData/Local/Temp/deveco/probe';
const UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36';
const BASE = 'https://dogemanga.com';

async function get(url) {
  const r = await fetch(url, { headers: { 'User-Agent': UA, 'Accept-Language': 'zh-TW,zh;q=0.9,en;q=0.8' } });
  const body = await r.text();
  console.log(`[${r.status}] ${url} (${body.length}B)`);
  return { status: r.status, body };
}

(async () => {
  try {
    const detail = await get(`${BASE}/m/gt9rgUMw?l=en`);
    fs.writeFileSync(path.join(FIX, 'doge_detail.html'), detail.body);
    const chm = [...detail.body.matchAll(/site-manga-thumbnail__link[^>]+href="([^"]+)"/g)].map((m) => m[1]);
    console.log('chapters:', chm.length);
    console.log('first:', chm[0]);
    console.log('last:', chm[chm.length - 1]);
    if (!chm.length) process.exit(1);
    const pid = chm[0].split('/').filter(Boolean).pop();

    const page = await get(`${BASE}/p/${pid}`);
    fs.writeFileSync(path.join(FIX, 'doge_page.html'), page.body);
    const imgs = [...page.body.matchAll(/data-page-image-url="([^"]+)"/g)].map((m) => m[1]);
    console.log('images:', imgs.length, imgs[0] ? imgs[0].substring(0, 110) : '(none)');

    // baozimh CDN 可达性
    const cdn = 'https://c-nd2-1.6wm.top/hp/wuliandianfeng/3877/1_26345810e1d3172c20a90510f91dc9eb.webp';
    const head = await fetch(cdn, { method: 'HEAD', headers: { 'User-Agent': UA, Referer: 'https://baozimh.org/' } });
    console.log(`[baozimh CDN HEAD ${head.status}] type=${head.headers.get('content-type')} len=${head.headers.get('content-length')}`);
    console.log('\n*** ALL PROBE OK');
  } catch (e) {
    console.log('!! probe failed:', e.message);
    process.exit(1);
  }
})();
