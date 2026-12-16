#!/usr/bin/env node
/**
 * 墨痕 Mohen - WebDAV 本地验证服务器（零三方依赖，Node >= 18）
 *
 * 用途：没有真实 NAS 时，用本机模拟一个标准 WebDAV 服务，供 App 真机/模拟器
 * 验证 WebDAVSource 的三条链路：PROPFIND 列目录 / Basic 认证 / 图片直链 GET。
 *
 * 用法：
 *   node tools/webdav-test-server.js            # 默认 0.0.0.0:8899，账号 test/test123
 *   node tools/webdav-test-server.js 9000       # 指定端口
 *   node tools/webdav-test-server.js 9000 anonymous   # 关闭认证（用户名 anonymous）
 *
 * App「图源管理 → WebDAV → 添加服务器」填写：
 *   名称：本地测试
 *   地址：http://<本机局域网IP>:8899
 *   用户名：test    密码：test123
 *   漫画根目录：留空
 *
 * 目录约定（自动在 tools/webdav-test-fixtures/ 生成，对齐 WebDAVSource）：
 *   根/作品A（章节目录型）/cover.png + 第1话/0001.png...   → 作品列表/章节列表/翻页
 *   根/作品B（散图型）/0001.png...                        → 「散图」章节分支
 *   根/作品C（封面回退型）/第1话/0001.png（无 cover）      → 封面取第一章第一张回退
 *
 * 注意：手机须与开发机在同一 WiFi；Windows 首次运行需在防火墙弹窗允许 node 入站。
 */
'use strict';

const http = require('http');
const fs = require('fs');
const path = require('path');
const os = require('os');
const zlib = require('zlib');

const PORT = Number(process.argv[2] || 8899);
const AUTH_USER = process.argv[3] || 'test';
const AUTH_PASS = process.argv[4] || 'test123';
const NO_AUTH = AUTH_USER === 'anonymous';
const ROOT = path.join(__dirname, 'webdav-test-fixtures');

// ==================== 纯色 PNG 生成（零依赖，用于验证渲染/翻页） ====================
let crcTable = null;
function crc32(buf) {
  if (crcTable === null) {
    crcTable = new Uint32Array(256);
    for (let n = 0; n < 256; n++) {
      let c = n;
      for (let k = 0; k < 8; k++) c = (c & 1) ? (0xEDB88320 ^ (c >>> 1)) >>> 0 : (c >>> 1) >>> 0;
      crcTable[n] = c >>> 0;
    }
  }
  let c = 0xFFFFFFFF;
  for (let i = 0; i < buf.length; i++) c = (crcTable[(c ^ buf[i]) & 0xFF] ^ (c >>> 8)) >>> 0;
  return (c ^ 0xFFFFFFFF) >>> 0;
}
function pngChunk(type, data) {
  const len = Buffer.alloc(4);
  len.writeUInt32BE(data.length, 0);
  const t = Buffer.from(type, 'ascii');
  const crc = Buffer.alloc(4);
  crc.writeUInt32BE(crc32(Buffer.concat([t, data])), 0);
  return Buffer.concat([len, t, data, crc]);
}
function solidPng(w, h, r, g, b) {
  const sig = Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]);
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(w, 0);
  ihdr.writeUInt32BE(h, 4);
  ihdr[8] = 8; ihdr[9] = 2; ihdr[10] = 0; ihdr[11] = 0; ihdr[12] = 0;
  const raw = Buffer.alloc((w * 3 + 1) * h);
  for (let y = 0; y < h; y++) {
    raw[y * (w * 3 + 1)] = 0;
    for (let x = 0; x < w; x++) {
      const o = y * (w * 3 + 1) + 1 + x * 3;
      raw[o] = r; raw[o + 1] = g; raw[o + 2] = b;
    }
  }
  return Buffer.concat([sig, pngChunk('IHDR', ihdr),
    pngChunk('IDAT', zlib.deflateSync(raw)), pngChunk('IEND', Buffer.alloc(0))]);
}
const PALETTE = [
  [204, 68, 68], [68, 136, 204], [68, 170, 102], [204, 153, 51],
  [153, 102, 204], [51, 170, 170], [221, 102, 153], [102, 119, 136]
];

function ensureFixtures() {
  fs.mkdirSync(ROOT, { recursive: true });
  const put = (rel, buf) => {
    const p = path.join(ROOT, rel);
    fs.mkdirSync(path.dirname(p), { recursive: true });
    if (!fs.existsSync(p)) fs.writeFileSync(p, buf);
  };
  // 作品A：章节目录型（验证 章节列表 + 翻页）
  put('作品A（章节目录）/cover.png', solidPng(240, 320, 204, 68, 68));
  for (let ch = 1; ch <= 2; ch++) {
    for (let pg = 1; pg <= 3; pg++) {
      const c = PALETTE[(ch * 3 + pg) % PALETTE.length];
      put(`作品A（章节目录）/第${ch}话/000${pg}.png`, solidPng(240, 360, c[0], c[1], c[2]));
    }
  }
  // 作品B：散图型（验证「散图」章节分支）
  for (let pg = 1; pg <= 2; pg++) {
    put(`作品B（散图）/000${pg}.png`, solidPng(240, 360, 68, 136, 204));
  }
  // 作品C：封面回退型（无 cover.png，验证从第一章第一张取封面）
  put('作品C（封面回退）/第1话/0001.png', solidPng(240, 360, 68, 170, 102));
}

// ==================== WebDAV 响应 ====================
function xmlEscape(s) {
  return s.replace(/&/g, '&amp;').replace(/</g, '&lt;')
    .replace(/>/g, '&gt;').replace(/"/g, '&quot;');
}
function hrefOf(uriPath) {
  // encodeURI 保留 '/'，把中文转成 %XX；WebDAVSource 会 decodeURIComponent 还原
  return encodeURI(uriPath);
}
function propResponse(uriPath, isDir, size) {
  const rt = isDir ? '<d:resourcetype><d:collection/></d:resourcetype>'
    : '<d:resourcetype/>';
  const len = isDir ? '' : `<d:getcontentlength>${size}</d:getcontentlength>`;
  return '<d:response>' +
    `<d:href>${xmlEscape(hrefOf(uriPath))}</d:href>` +
    `<d:propstat><d:prop>${rt}${len}<d:displayname>${xmlEscape(uriPath.split('/').filter(Boolean).pop() || '/')}</d:displayname></d:prop>` +
    '<d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>';
}
function multistatus(uriPath, entries) {
  return '<?xml version="1.0" encoding="utf-8"?>' +
    '<d:multistatus xmlns:d="DAV:">' +
    propResponse(uriPath.endsWith('/') ? uriPath : uriPath + '/', true, 0) +
    entries + '</d:multistatus>';
}
function listDir(fsDir, uriPrefix) {
  let out = '';
  const names = fs.readdirSync(fsDir).sort((a, b) => a.localeCompare(b, 'zh-CN'));
  for (const name of names) {
    const full = path.join(fsDir, name);
    let st;
    try { st = fs.statSync(full); } catch (e) { continue; }
    const isDir = st.isDirectory();
    const uri = uriPrefix + name + (isDir ? '/' : '');
    out += propResponse(uri, isDir, isDir ? 0 : st.size);
  }
  return out;
}
function checkAuth(req, res) {
  if (NO_AUTH) return true;
  const header = req.headers['authorization'] || '';
  const expect = 'Basic ' + Buffer.from(`${AUTH_USER}:${AUTH_PASS}`).toString('base64');
  if (header !== expect) {
    res.writeHead(401, { 'WWW-Authenticate': `Basic realm="MohenTest"`, 'Content-Type': 'text/plain' });
    res.end('401 Unauthorized');
    return false;
  }
  return true;
}
function uriToFs(uriPath) {
  const rel = decodeURIComponent(uriPath).replace(/^\/+/, '');
  const full = path.resolve(ROOT, rel);
  if (full !== ROOT && !full.startsWith(ROOT + path.sep)) return null; // 防目录穿越
  return full;
}

const server = http.createServer((req, res) => {
  const rawUrl = decodeURIComponent((req.url || '/').split('?')[0]);
  const method = (req.method || '').toUpperCase();
  console.log(`[${new Date().toISOString().slice(11, 19)}] ${method} ${rawUrl}`);

  if (method === 'OPTIONS') {
    res.writeHead(200, { 'DAV': '1,2', 'Allow': 'OPTIONS,PROPFIND,GET,HEAD' });
    return res.end();
  }
  if (!checkAuth(req, res)) {
    console.log('  -> 401 (认证失败；App 用户名/密码应为 test/test123)');
    return;
  }
  const fsPath = uriToFs((req.url || '/').split('?')[0]);
  if (fsPath === null) {
    res.writeHead(403); return res.end('403 Forbidden');
  }
  let st;
  try { st = fs.statSync(fsPath); } catch (e) {
    res.writeHead(404, { 'Content-Type': 'text/plain' });
    return res.end('404 Not Found');
  }

  if (method === 'PROPFIND' || (method === 'GET' && st.isDirectory())) {
    if (method === 'GET' && st.isDirectory()) {
      console.log('  -> 收到 GET 目录：customMethod=PROPFIND 可能未生效！');
      res.writeHead(405, { 'Content-Type': 'text/plain' });
      return res.end('PROPFIND required');
    }
    const depth = req.headers['depth'] || '1';
    const entries = depth === '0' ? '' : listDir(fsPath, rawUrl.endsWith('/') ? rawUrl : rawUrl + '/');
    const body = multistatus(rawUrl, entries);
    res.writeHead(207, { 'Content-Type': 'application/xml; charset=utf-8' });
    console.log(`  -> 207 PROPFIND (${(body.length / 1024).toFixed(1)}KB, Depth=${depth})`);
    return res.end(body);
  }
  if (method === 'GET' || method === 'HEAD') {
    const buf = fs.readFileSync(fsPath);
    const ext = path.extname(fsPath).toLowerCase();
    const type = ext === '.png' ? 'image/png' : ext === '.jpg' || ext === '.jpeg'
      ? 'image/jpeg' : 'application/octet-stream';
    res.writeHead(200, { 'Content-Type': type, 'Content-Length': buf.length });
    console.log(`  -> 200 ${type} ${(buf.length / 1024).toFixed(1)}KB`);
    return res.end(method === 'HEAD' ? undefined : buf);
  }
  res.writeHead(405); res.end('405 Method Not Allowed');
});

function lanIPs() {
  const out = [];
  const ifaces = os.networkInterfaces();
  for (const name of Object.keys(ifaces)) {
    for (const it of ifaces[name] || []) {
      if (it.family === 'IPv4' && !it.internal) out.push(`${name}: ${it.address}`);
    }
  }
  return out;
}

if (require.main === module) {
  ensureFixtures();
  server.listen(PORT, '0.0.0.0', () => {
    console.log('====================================================');
    console.log(' 墨痕 WebDAV 本地验证服务器已启动');
    console.log(` 端口: ${PORT}    认证: ${NO_AUTH ? '关闭(anonymous)' : `${AUTH_USER}/${AUTH_PASS}`}`);
    console.log(` 测试目录: ${ROOT} (已自动生成)`);
    console.log(' App 填入的地址:');
    for (const ip of lanIPs()) console.log(`   http://${ip.split(': ')[1]}:${PORT}`);
    console.log(' 手机须与本机同一 WiFi；Windows 防火墙需允许 node 入站。');
    console.log(' Ctrl+C 停止。');
    console.log('====================================================');
  });
}

module.exports = { server, ensureFixtures, ROOT, solidPng };
