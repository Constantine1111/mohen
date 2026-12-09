/** 探针 v2：301 Location + storage-b 真实 DNS（DoH 对照系统 DNS）+ 跟随重定向 */
const https = require('https');
const http = require('http');
const crypto = require('crypto');

const API_HOST = 'picaapi.picacomic.com';
const API_KEY = 'C69BAF41DA5ABD1FFEDC6D2FEA56B';
const SECRET = '~d}$Q7$eIni=V)9\\RK/P.RM4;9[7|@/CA}b~OW!3?EV`:<>M7pddUBL5n|0/*Cn';
// 凭据已脱敏：经环境变量 BIKA_USER / BIKA_PASS 注入，不入库
const USER = process.env.BIKA_USER || '';
const PASS = process.env.BIKA_PASS || '';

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
  const opt = { host: ip, servername: API_HOST, path: '/' + path, method, headers };
  const body = obj ? JSON.stringify(obj) : undefined;
  return req('https:', opt, body).then((r) => ({ status: r.status, doc: JSON.parse(r.body.toString()) }));
}

(async () => {
  // DNS 对照
  const doh = await req('https:', { host: '223.5.5.5', path: '/resolve?name=storage-b.picacomic.com&type=1', method: 'GET', headers: { accept: 'application/dns-json' } });
  console.log('DoH 223.5.5.5 storage-b A:', JSON.stringify(JSON.parse(doh.body.toString()).Answer || []));
  const dohApi = await req('https:', { host: '223.5.5.5', path: '/resolve?name=picaapi.picacomic.com&type=1', method: 'GET', headers: { accept: 'application/dns-json' } });
  console.log('DoH 223.5.5.5 picaapi A:', JSON.stringify(JSON.parse(dohApi.body.toString()).Answer || []));

  // 登录
  const init = await req('http:', { host: '68.183.234.72', path: '/init', method: 'GET', headers: { 'User-Agent': 'okhttp/3.8.1' } });
  const ip = JSON.parse(init.body.toString()).addresses[0];
  console.log('分流 IP:', ip);
  const login = await apiCall(ip, 'POST', 'auth/sign-in', '', { email: USER, password: PASS });
  const token = login.doc.data.token;

  // 拿一张页图（直链型）
  const pop = await apiCall(ip, 'GET', 'comics?page=1&s=dd', token);
  const c0 = pop.doc.data.comics.docs[0];
  const eps = await apiCall(ip, 'GET', 'comics/' + c0._id + '/eps?page=1', token);
  const order = eps.doc.data.eps.docs[0].order;
  const pages = await apiCall(ip, 'GET', 'comics/' + c0._id + '/order/' + order + '/pages?page=1', token);
  const media = pages.doc.data.pages.docs[0].media;
  const mHost = media.fileServer.replace(/^https?:\/\//, '').replace(/\/$/, '');
  const mPath = '/static/' + media.path;
  console.log('页图:', mHost + mPath);

  // C 变体：https 打分流 IP，SNI/Host=storage-b —— 打印 Location
  const c1 = await req('https:', { host: ip, servername: mHost, path: mPath, method: 'GET', headers: { Host: mHost, 'User-Agent': 'okhttp/3.8.1' } });
  console.log('[C https/SNI] HTTP', c1.status, '| Location:', c1.headers.location || '-', '| server:', c1.headers.server || '-');

  // 若 Location 是完整 URL，试跟随一次
  if (c1.headers.location) {
    const loc = new URL(c1.headers.location);
    try {
      const c2 = await req('https:', { host: ip, servername: loc.hostname, path: loc.pathname + loc.search, method: 'GET', headers: { Host: loc.hostname, 'User-Agent': 'okhttp/3.8.1' } });
      console.log('[C-follow] HTTP', c2.status, 'type=', c2.headers['content-type'] || '-', 'len=', c2.body.length, c2.body.length > 1000 ? 'IMAGE-OK' : c2.body.toString('utf8').slice(0, 100));
    } catch (e) { console.log('[C-follow] ERR', e.message); }
  }

  // E：DoH 解析出的真实 IP 直连 https
  const answers = (JSON.parse(doh.body.toString()).Answer || []).filter((a) => a.type === 1);
  for (const a of answers) {
    try {
      const e = await req('https:', { host: a.data, servername: mHost, path: mPath, method: 'GET', headers: { Host: mHost, 'User-Agent': 'okhttp/3.8.1' } });
      console.log('[E https 真实IP ' + a.data + '] HTTP', e.status, 'type=', e.headers['content-type'] || '-', 'len=', e.body.length, e.body.length > 1000 ? 'IMAGE-OK' : e.body.toString('utf8').slice(0, 100));
    } catch (err) { console.log('[E https 真实IP ' + a.data + '] ERR', err.message); }
  }
})().catch((e) => { console.error('FATAL', e.message); process.exit(1); });
