/** 探针 v3：封面 imgproxy URL 的 301 重定向链（确认最终落在哪个主机） */
const https = require('https');
const http = require('http');
const crypto = require('crypto');

const API_HOST = 'picaapi.picacomic.com';
const API_KEY = 'C69BAF41DA5ABD1FFEDC6D2FEA56B';
const SECRET = '~d}$Q7$eIni=V)9\\RK/P.RM4;9[7|@/CA}b~OW!3?EV`:<>M7pddUBL5n|0/*Cn';

function req(schema, opt, body) {
  return new Promise((resolve, reject) => {
    const mod = schema === 'https:' ? https : http;
    const r = mod.request(opt, (res) => {
      const chunks = [];
      res.on('data', (c) => chunks.push(c));
      res.on('end', () => resolve({ status: res.statusCode, headers: res.headers, body: Buffer.concat(chunks) }));
    });
    r.on('error', reject);
    r.setTimeout(15000, () => { r.destroy(new Error('timeout')); });
    if (body) r.write(body);
    r.end();
  });
}

function apiCall(ip, method, path, token, obj) {
  const time = String(Math.floor(Date.now() / 1000));
  const nonce = crypto.randomBytes(16).toString('hex');
  const raw = (path + time + nonce + method + API_KEY).toLowerCase();
  const sig = crypto.createHmac('sha256', SECRET).update(raw).digest('hex');
  const headers = {
    'Host': API_HOST,
    'api-key': API_KEY, 'app-channel': '2', 'app-version': '2.2.1.3.3.4',
    'app-uuid': 'defaultUuid', 'app-platform': 'android', 'app-build-version': '44',
    'User-Agent': 'okhttp/3.8.1', 'accept': 'application/vnd.picacomic.com.v1+json',
    'image-quality': 'original', 'Content-Type': 'application/json; charset=UTF-8',
    'time': time, 'nonce': nonce, 'signature': sig, 'authorization': token
  };
  return req('https:', { host: ip, servername: API_HOST, path: '/' + path, method, headers }, obj ? JSON.stringify(obj) : undefined)
    .then((r) => ({ status: r.status, doc: JSON.parse(r.body.toString()) }));
}

(async () => {
  const init = await req('http:', { host: '68.183.234.72', path: '/init', method: 'GET', headers: { 'User-Agent': 'okhttp/3.8.1' } });
  const ip = JSON.parse(init.body.toString()).addresses[0];
  console.log('分流 IP:', ip);
  const login = await apiCall(ip, 'POST', 'auth/sign-in', '', { email: process.env.BIKA_USER || '', password: process.env.BIKA_PASS || '' });
  const token = login.doc.data.token;
  const pop = await apiCall(ip, 'GET', 'comics?page=1&s=dd', token);
  const c0 = pop.doc.data.comics.docs[0];
  const fsHost = c0.thumb.fileServer.replace(/^https?:\/\//, '').replace(/\/$/, '');
  const path = '/static/' + c0.thumb.path;

  // 手动跟随重定向（每跳仍打分流 IP，模拟 StaticDnsRule）
  let curPath = path;
  for (let hop = 1; hop <= 4; hop++) {
    const r = await req('https:', { host: ip, servername: fsHost, path: curPath, method: 'GET', headers: { Host: fsHost, 'User-Agent': 'okhttp/3.8.1' } });
    const ct = r.headers['content-type'] || '-';
    console.log(`[hop${hop}] HTTP ${r.status} type=${ct} len=${r.body.length} Location=${r.headers.location || '-'}`);
    if (r.status === 200 && r.body.length > 1000 && ct.startsWith('image/')) {
      console.log('封面 IMAGE-OK，最终主机仍是', fsHost);
      return;
    }
    if (r.headers.location) {
      const loc = new URL(r.headers.location);
      if (loc.hostname !== fsHost) {
        console.log('!! 重定向跨主机:', loc.hostname, '—— 静态 DNS 规则覆盖不到');
        return;
      }
      curPath = loc.pathname + loc.search;
    } else {
      console.log('非图片且无 Location:', r.body.toString('utf8').slice(0, 200));
      return;
    }
  }
})().catch((e) => { console.error('FATAL', e.message); process.exit(1); });
