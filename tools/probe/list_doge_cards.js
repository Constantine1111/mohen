const fs = require('fs');
const dto = JSON.parse(fs.readFileSync('doge_search.json', 'utf8'));
for (let i = 0; i < dto.manga_cards.length; i++) {
  const idm = dto.manga_cards[i].match(/data-manga-id="([^"]+)"/);
  const tm = dto.manga_cards[i].match(/manga-title[^>]*>\s*([^<\s][^<]*)</);
  if (idm && tm) { console.log(i, idm[1], '|', tm[1].trim()); }
}
