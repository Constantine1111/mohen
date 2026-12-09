/** 探测 baozimh.org（GoDa 架构）：hots 列表 → 详情 → API 章节 → API 页图，验证 + 存 fixture */
const fs = require('fs');
const path = require('path');
const FIX = 'C:/Users/11949/AppData/Local/Temp/deveco/probe';
const UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36';
const H = { 'User-Agent': UA, 'Accept-Language': 'zh-TW,zh;q=0.9' };
const BASE = 'https://baozimh.org';

async function get(url, extra) {
  const r = await fetch(url, { headers: { ...H, ...(extra || {}) }, redirect: 'follow' });
  const body = await r.text();
  console.log(`[${r.status}] ${url} (${body.length}B)`);
  return { status: r.status, body };
}

(async () => {
  try {
    const hots = await get(`${BASE}/hots/page/1`);
    fs.writeFileSync(path.join(FIX, 'bzorg_hots.html'), hots.body);
    const links = [...hots.body.matchAll(/href="\/manga\/([^"]+)"[^>]*>/g)].map((m) => m[1]);
    console.log('manga keys sample:', [...new Set(links)].slice(0, 5));
    const key = [...new Set(links)][0];
    if (!key) { console.log('!! hots 未匹配到漫画链接'); process.exit(1); }

    const detail = await get(`${BASE}/manga/${key}`);
    fs.writeFileSync(path.join(FIX, 'bzorg_detail.html'), detail.body);
    const mid = (detail.body.match(/id="mangachapters"[^>]*data-mid="(\d+)"/) || [])[1];
    console.log('mangaId:', mid);
    if (!mid) { console.log('!! 未找到 data-mid'); process.exit(1); }

    const api = 'https://api-get-v3.mgsearcher.com';
    const chList = await get(`${api}/api/manga/get?mid=${mid}&mode=all`);
    fs.writeFileSync(path.join(FIX, 'bzorg_chapters.json'), chList.body);
    let chapters = [];
    try { chapters = JSON.parse(chList.body).data.chapters || []; } catch (e) {}
    console.log('chapters:', chapters.length, chapters[0] ? JSON.stringify(chapters[0]).substring(0, 200) : '');
    if (!chapters.length) process.exit(1);
    const ch = chapters[chapters.length - 1]; // 网站是倒序，取最早一章（data 里 reversed 后为最新在最后）
    const cid = ch.id;

    const pageInfo = await get(`${api}/api/v2/chapter/getinfo?m=${mid}&c=${cid}`);
    fs.writeFileSync(path.join(FIX, 'bzorg_pages.json'), pageInfo.body);
    let images = '';
    try { images = JSON.parse(pageInfo.body).data.info.images.images; } catch (e) {}
    console.log('obfuscated images head:', images ? images.substring(0, 90) : '(none)');
    console.log('\n*** baozimh.org probe OK');
  } catch (e) {
    console.log('!! probe failed:', e.message);
    process.exit(1);
  }
})();
