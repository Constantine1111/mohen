/** 探测 dogemanga.com（漫画狗）全链路 + baozimh 图片 CDN 可达性 */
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
    // ===== 漫画狗链路 =====
    const s = await get(`${BASE}/_search`);
    fs.writeFileSync(path.join(FIX, 'doge_search.json'), s.body);
    let dto = null;
    try { dto = JSON.parse(s.body); } catch (e) {}
    if (!dto || !Array.isArray(dto.manga_cards)) { console.log('!! _search 非预期 JSON'); process.exit(1); }
    console.log('cards:', dto.manga_cards.length, 'next:', dto.next);
    const idm = dto.manga_cards[0].match(/data-manga-id="([^"]+)"/);
    const titlem = dto.manga_cards[0].match(/site-card__manga-title[^>]*>([^<]+)</);
    console.log('first card:', idm && idm[1], '|', titlem && titlem[1]);

    const detail = await get(`${BASE}/m/${idm[1]}?l=en`);
    fs.writeFileSync(path.join(FIX, 'doge_detail.html'), detail.body);
    const chm = [...detail.body.matchAll(/site-manga-thumbnail__link[^>]+href="([^"]+)"/g)].map((m) => m[1]);
    console.log('chapter links:', chm.length, chm[0] || '');
    if (!chm.length) process.exit(1);
    const pid = chm[0].split('/').filter(Boolean).pop();

    const page = await get(`${BASE}/p/${pid}`);
    fs.writeFileSync(path.join(FIX, 'doge_page.html'), page.body);
    const imgs = [...page.body.matchAll(/data-page-image-url="([^"]+)"/g)].map((m) =>m[1]);
    console.log('images:', imgs.length, imgs[0] ? imgs[0].substring(0, 100) : '(none)');

    // ===== baozimh 图片 CDN 可达性 =====
    const cdn = 'https://c-nd2-1.6wm.top/hp/wuliandianfeng/3877/1_26345810e1d3172c20a90510f91dc9eb.webp';
    const head = await fetch(cdn, { method: 'HEAD', headers: { 'User-Agent': UA, Referer: 'https://baozimh.org/' } });
    console.log(`[CDN HEAD ${head.status}] ${cdn} type=${head.headers.get('content-type')} len=${head.headers.get('content-length')}`);

    console.log('\n*** dogemanga + baozimh CDN probe OK');
  } catch (e) {
    console.log('!! probe failed:', e.message);
    process.exit(1);
  }
})();
