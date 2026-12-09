/** 检查 dogemanga 详情页 tab pane 结构 */
const fs = require('fs');
const { DOMParser } = require('linkedom');
globalThis.DOMParser = DOMParser;

const doc = new DOMParser().parseFromString(fs.readFileSync('../doge_detail.html', 'utf8'), 'text/html');
const panes = doc.querySelectorAll('[id^="site-manga__tab-pane"]');
console.log('panes:', [...panes].map((p) => p.id + ':' + p.querySelectorAll('.site-manga-thumbnail__link').length).join(' | '));
const all = doc.querySelectorAll('#site-manga__tab-pane-all .site-manga-thumbnail__link');
console.log('pane-all links:', all.length);
const firstName = all[0].querySelector('span.text-center');
const lastName = all[all.length - 1].querySelector('span.text-center');
console.log('first:', all[0].getAttribute('href'), '|', firstName ? firstName.textContent.trim() : '?');
console.log('last:', all[all.length - 1].getAttribute('href'), '|', lastName ? lastName.textContent.trim() : '?');
// 中间抽样
for (const i of [1, 2, 400, 798]) {
  const s = all[i].querySelector('span.text-center');
  console.log(`[${i}]`, all[i].getAttribute('href'), '|', s ? s.textContent.trim() : '?');
}
