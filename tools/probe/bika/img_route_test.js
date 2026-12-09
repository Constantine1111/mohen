/**
 * 哔咔图片路由探针：确认封面/页图经哪种通道可取到
 *  A: https://storage 域名直连（系统 DNS，对照组）
 *  B: http://{分流IP}/static/{path}（纯 HTTP 打 IP，Host=IP）
 *  C: https 打分流 IP + SNI/Host=storage 域名（等价 ChannelDns）
 *  D: http 打分流 IP + Host=storage 域名（纯 HTTP 仿 SNI）
 * 另记录 API 实际返回的 fileServer 值。
 */
const https = require('https');
const http = require('http');
const crypto = require('crypto');

const API_HOST = 'picaapi.picacomic.com';
const INIT_URL = 'http://68.183.234.72/init';
const API_KEY = 'C69BAF41DA5ABD1FFEDC6D2FEA56B';
const SECRET = '~d}$Q7$eIni=V)9\\RK/P.RM4;9[7|@/CA}b~OW!3?EV`:<>M7pddUBL5n|0/*Cn';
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

/** API 请求：https 打分流 IP，SNI/Host=picaapi（等价 rcp opts.resolve） */
function apiGet(ip, path, token) {
  const time = String(Math.floor(Date.now() / 1000));
  const nonce = crypto.randomBytes(16).toString('hex');
  const raw = (path + time + nonce + 'GET' + API_KEY).toLowerCase();
  const sig = crypto.createHmac('sha256', SECRET).update(raw).digest('hex');
  const headers = {
    'Host': API_HOST,
    'api-key': API_KEY, 'app-channel': '2', 'app-version': '2.2.1.3.3.4',
    'app-uuid': 'defaultUuid', 'app-platform': 'android', 'app-build-version': '44',
    'User-Agent': 'okhttp/3.8.1', 'accept': 'application/vnd.picacomic.com.v1+json',
    'image-quality': 'original', 'Content-Type': 'application/json; charset=UTF-8',
    'time': time, 'nonce': nonce, 'signature': sig, 'authorization': token
  };
  return req('https:', { host: ip, servername: API_HOST, path: '/' + path, method: 'GET', headers });
}

function apiPost(ip, path, token, obj) {
  const time = String(Math.floor(Date.now() / 1000));
  const nonce = crypto.randomBytes(16).toString('hex');
  const raw = (path + time + nonce + 'POST' + API_KEY).toLowerCase();
  const sig = crypto.createHmac('sha256', SECRET).update(raw).digest('hex');
  const body = JSON.stringify(obj);
  const headers = {
    'Host': API_HOST,
    'api-key': API_KEY, 'app-channel': '2', 'app-version': '2.2.1.3.3.4',
    'app-uuid': 'defaultUuid', 'app-platform': 'android', 'app-build-version': '44',
    'User-Agent': 'okhttp/3.8.1', 'accept': 'application/vnd.picacomic.com.v1+json',
    'image-quality': 'original', 'Content-Type': 'application/json; charset=UTF-8',
    'time': time, 'nonce': nonce, 'signature': sig, 'authorization': token
  };
  return req('https:', { host: ip, servername: API_HOST, path: '/' + path, method: 'POST', headers }, body);
}

function imgHead(buf) {
  if (!buf || buf.length === 0) return '(empty)';
  const b = buf.slice(0, 4);
  if (b[0] === 0xFF && b[1] === 0xD8) return 'JPEG ' + buf.length + 'B';
  if (b[0] === 0x89 && b[1] === 0x50) return 'PNG ' + buf.length + 'B';
  if (buf.length < 400) return 'TEXT: ' + buf.toString('utf8').slice(0, 120);
  return 'BIN ' + buf.length + 'B ' + b.toString('hex');
}

async function tryVariant(name, schema, hostIp, sni, hostHeader, path, extraHeaders) {
  const headers = { 'User-Agent': 'okhttp/3.8.1' };
  if (hostHeader) headers['Host'] = hostHeader;
  Object.assign(headers, extraHeaders || {});
  const opt = { host: hostIp, path: path, method: 'GET', headers: headers };
  if (sni) opt.servername = sni;
  try {
    const r = await req(schema, opt);
    console.log(`  [${name}] HTTP ${r.status} type=${r.headers['content-type'] || '-'} ${imgHead(r.body)}`);
    return r.status === 200 && r.body.length > 1000;
  } catch (e) {
    console.log(`  [${name}] ERR ${e.message}`);
    return false;
  }
}

(async () => {
  // 1. init
  const init = await req('http:', { host: '68.183.234.72', path: '/init', method: 'GET', headers: { 'User-Agent': 'okhttp/3.8.1' } });
  const ip = JSON.parse(init.body.toString()).addresses[0];
  console.log('分流 IP:', ip);

  // 2. login
  const login = await apiPost(ip, 'auth/sign-in', '', { email: USER, password: PASS });
  const token = JSON.parse(login.body.toString()).data.token;
  console.log('登录:', login.status, token ? 'OK' : 'FAIL');

  // 3. 人气第 1 本
  const pop = await apiGet(ip, 'comics?page=1&s=dd', token);
  const doc = JSON.parse(pop.body.toString());
  const c0 = doc.data.comics.docs[0];
  console.log('示例漫画:', c0.title, '| fileServer=', c0.thumb.fileServer, '| path=', c0.thumb.path);
  const fsHost = c0.thumb.fileServer.replace(/^https?:\/\//, '').replace(/\/$/, '');
  const imgPath = '/static/' + c0.thumb.path;

  console.log('封面路由测试 (' + fsHost + imgPath.slice(0, 50) + '...)');
  await tryVariant('A https 域名直连', 'https:', fsHost, fsHost, null, imgPath);
  await tryVariant('B http 打IP Host=IP', 'http:', ip, null, null, imgPath);
  await tryVariant('C https 打IP SNI=域名', 'https:', ip, fsHost, fsHost, imgPath);
  await tryVariant('D http 打IP Host=域名', 'http:', ip, null, fsHost, imgPath);

  // 4. 章节页图（取第 1 本第 1 话第 1 页）
  const id = c0._id;
  const eps = await apiGet(ip, 'comics/' + id + '/eps?page=1', token);
  const order = JSON.parse(eps.body.toString()).data.eps.docs[0].order;
  const pages = await apiGet(ip, 'comics/' + id + '/order/' + order + '/pages?page=1', token);
  const media = JSON.parse(pages.body.toString()).data.pages.docs[0].media;
  console.log('页图 fileServer=', media.fileServer, '| path=', media.path);
  const mHost = media.fileServer.replace(/^https?:\/\//, '').replace(/\/$/, '');
  const mPath = '/static/' + media.path;
  console.log('页图路由测试:');
  await tryVariant('B http 打IP Host=IP', 'http:', ip, null, null, mPath);
  await tryVariant('C https 打IP SNI=域名', 'https:', ip, mHost, mHost, mPath);
  await tryVariant('D http 打IP Host=域名', 'http:', ip, null, mHost, mPath);
})().catch((e) => { console.error('FATAL', e.message); process.exit(1); });
