/** 核对 baozimh.org hots 页的 GoDa 结构 */
const fs = require('fs');
const { DOMParser } = require('linkedom');
globalThis.DOMParser = DOMParser;

const html = fs.readFileSync('../bzorg_hots.html', 'utf8');
const doc = new DOMParser().parseFromString(html, 'text/html');

// 卡片
const cards = doc.querySelectorAll('.container > .cardlist .pb-2 a');
console.log('cards:', cards.length);
if (cards.length) {
  const c = cards[0];
  console.log('card href:', c.getAttribute('href'));
  console.log('card h3:', c.querySelector('h3') ? c.querySelector('h3').textContent.trim() : '(none)');
  const img = c.querySelector('img');
  console.log('card img src:', img ? img.getAttribute('src') : '(none)');
}

// 翻页
const next = doc.querySelector('a[aria-label="下一頁"] button');
console.log('next-page marker:', next ? 'FOUND' : '(none)');
const alt = doc.querySelector('a[aria-label="NEXT"] button');
console.log('next-page EN marker:', alt ? 'FOUND' : '(none)');

// 分类（h2 → parent → parent → a）
const h2 = doc.querySelector('h2');
console.log('h2 text:', h2 ? h2.textContent.trim() : '(none)');
if (h2) {
  let box = h2.parentElement ? h2.parentElement.parentElement : null;
  if (box) {
    const links = box.querySelectorAll('a');
    console.log('genre links:', links.length);
    [...links].slice(0, 8).forEach((a) => console.log('  ', a.textContent.trim(), '->', a.getAttribute('href')));
  }
}
