/** 探针 v4：img.picacomic.com 经分流 IP + SNI 能否出图（封面重定向第二跳） */
const https = require('https');
const http = require('http');
const crypto = require('crypto');

const API_HOST = 'picaapi.picacomic.com';
const API_KEY = 'C69BAF41DA5ABD1FFEDC6D2FEA56B';
const SECRET = '~d}$Q7$eIni=V)9\\RK/P.RM4;9[7|@/CA}b~OW!3?EV`:<>M7pddUBL5n|0/*Cn';

function req(schema, opt) {
  return new Promise((resolve, reject) => {
    const mod = schema === 'https:' ? https : http;
    const r = mod.request(opt, (res) => {
      const chunks = [];
      res.on('data', (c) => chunks.push(c));
      res.on('end', () => resolve({ status: res.statusCode, headers: res.headers, body: Buffer.concat(chunks) }));
    });
    r.on('error', reject);
    r.setTimeout(15000, () => { r.destroy(new Error('timeout')); });
    r.end();
  });
}

(async () => {
  const init = await req('http:', { host: '68.183.234.72', path: '/init', method: 'GET', headers: { 'User-Agent': 'okhttp/3.8.1' } });
  const ip = JSON.parse(init.body.toString()).addresses[0];
  console.log('分流 IP:', ip);

  // 直接取上一轮拿到的封面重定向目标（img.picacomic.com）
  const imgHost = 'img.picacomic.com';
  const imgPath = '/AFARQ3Pnc8kNlx0GH8XYOahBxCBPK3JfexVtdQgbVEs/rs:fill:300:400:0/g:sm/aHR0cHM6Ly9zdG9yYWdlLWIucGljYWNvbWljLmNvbS9zdGF0aWMvc3ViX3N0b3JhZ2VfMS9jNS84ZS9jNThlYWI2My0wNTVhLTRiNTEtYjA0MS03NDk4ODNmNjExNmMuanBn.jpg';
  const r = await req('https:', { host: ip, servername: imgHost, path: imgPath, method: 'GET', headers: { Host: imgHost, 'User-Agent': 'okhttp/3.8.1' } });
  console.log(`[img.picacomic via CF IP] HTTP ${r.status} type=${r.headers['content-type'] || '-'} len=${r.body.length} ${r.body.length > 1000 && (r.headers['content-type'] || '').startsWith('image/') ? 'IMAGE-OK' : r.body.toString('utf8').slice(0, 150)}`);
})().catch((e) => { console.error('FATAL', e.message); process.exit(1); });
