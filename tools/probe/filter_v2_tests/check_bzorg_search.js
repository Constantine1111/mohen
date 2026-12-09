/** 核对 baozimh 搜索页与 /manga 列表页的卡片结构 */
const fs = require('fs');
const { DOMParser } = require('linkedom');
globalThis.DOMParser = DOMParser;

for (const f of ['../bzorg_search.html', '../bzorg_manga_p1.html']) {
  const doc = new DOMParser().parseFromString(fs.readFileSync(f, 'utf8'), 'text/html');
  const cards = doc.querySelectorAll('.container > .cardlist .pb-2 a');
  const title = doc.title;
  console.log(`[${f}] title=${title.trim()} cards=${cards.length}`);
  if (cards.length) {
    const c = cards[0];
    const h3 = c.querySelector('h3');
    console.log('   first:', h3 ? h3.textContent.trim() : '?', '->', c.getAttribute('href'));
  }
  console.log('   next:', doc.querySelector('a[aria-label="下一頁"] button') ? 'YES' : 'NO');
}
