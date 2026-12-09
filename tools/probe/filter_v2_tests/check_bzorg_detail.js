/** 核对 baozimh.org 分类筛选页 + 详情页字段结构 */
const fs = require('fs');
const { DOMParser } = require('linkedom');
globalThis.DOMParser = DOMParser;

// ===== 分类筛选页 =====
const jp = new DOMParser().parseFromString(fs.readFileSync('../bzorg_jp.html', 'utf8'), 'text/html');
const jpCards = jp.querySelectorAll('.container > .cardlist .pb-2 a');
console.log('[manga-genre/jp] cards:', jpCards.length);
[...jpCards].slice(0, 5).forEach((c) => {
  const h3 = c.querySelector('h3');
  console.log('  ', h3 ? h3.textContent.trim() : '?', '->', c.getAttribute('href'));
});
console.log('  next:', jp.querySelector('a[aria-label="下一頁"] button') ? 'YES' : 'NO');

// ===== 详情页（GoDa parseMangaDetails 结构）=====
const doc = new DOMParser().parseFromString(fs.readFileSync('../bzorg_detail.html', 'utf8'), 'text/html');
const mc = doc.querySelector('#mangachapters');
console.log('\n[detail] data-mid:', mc ? mc.getAttribute('data-mid') : '(none)');
const main = doc.querySelector('main');
const h1 = main ? main.querySelector('h1') : null;
console.log('[detail] h1 title:', h1 ? h1.textContent.trim() : '(none)');
if (h1) {
  console.log('[detail] status child:', h1.children[0] ? h1.children[0].textContent.trim() : '(none)');
  const parent2 = h1.parentElement ? h1.parentElement.parentElement : null;
  if (parent2) {
    const els = [...parent2.children];
    console.log('[detail] siblings:', els.length, els.map((e) => e.tagName).join(','));
    // elements[1] 作者 / [2] 分类 / [3] 标签 / [4] 简介
    if (els[1]) {
      const links = [...els[1].querySelectorAll('a')].map((a) => a.textContent.trim());
      console.log('[detail] authors:', links);
    }
    if (els[2]) {
      const links = [...els[2].querySelectorAll('a')].map((a) => a.textContent.trim());
      console.log('[detail] genres:', links.slice(0, 10));
    }
    if (els[3]) {
      const links = [...els[3].querySelectorAll('a')].map((a) => a.textContent.trim().replace(/^#/, ''));
      console.log('[detail] tags:', links.slice(0, 12));
    }
    if (els[4]) {
      console.log('[detail] desc head:', els[4].textContent.trim().substring(0, 60));
    }
  }
}
const cover = doc.querySelector('img.object-cover');
console.log('[detail] cover:', cover ? cover.getAttribute('src').substring(0, 90) : '(none)');
