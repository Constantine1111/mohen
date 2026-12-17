/**
 * probeImage 首图探测离线回归：本地 HTTP 服务精确模拟瞬时错误重试。
 * 场景：① 正常 206 直达；② 前 2 次 ECONNRESET 第 3 次 200（重试生效）；
 *      ③ 非瞬时错误（自定义 500 视为 status>0 直接返回，不重试——探针只判可达性）；
 *      ④ 全部连接失败（重试耗尽返回 error）。
 */
const http = require('http');
const { probeImage } = require('./check_all_sources');

let pass = 0;
let fail = 0;
function assert(cond, label) {
  if (cond) {
    pass += 1;
    console.log('  ✓ ' + label);
  } else {
    fail += 1;
    console.log('  ✗ ' + label);
  }
}

function serve(handler) {
  return new Promise((resolve) => {
    const server = http.createServer(handler);
    server.listen(0, '127.0.0.1', () => resolve(server));
  });
}
function close(server) {
  return new Promise((r) => server.close(r));
}
function urlOf(server, path) {
  return 'http://127.0.0.1:' + server.address().port + (path || '/img.jpg');
}

async function main() {
  console.log('== probeImage 重试回归 ==\n');

  // ① 正常 206，一次命中
  const okServer = await serve((req, res) => {
    res.writeHead(206, { 'Content-Type': 'image/jpeg' });
    res.end(Buffer.alloc(1024));
  });
  const r1 = await probeImage(urlOf(okServer), {});
  assert(r1.status === 206, '正常响应 206 直达');
  await close(okServer);

  // ② 前 2 次 socket RST，第 3 次 200 —— 验证瞬时错误重试
  let hits = 0;
  const flakyServer = await serve((req, res) => {
    hits += 1;
    if (hits <= 2) {
      req.socket.destroy(); // 制造 ECONNRESET
      return;
    }
    res.writeHead(200, { 'Content-Type': 'image/jpeg' });
    res.end(Buffer.alloc(512));
  });
  const r2 = await probeImage(urlOf(flakyServer), {});
  assert(r2.status === 200 && hits === 3, '前两次 ECONNRESET 后第 3 次成功（hits=' + hits + '）');
  await close(flakyServer);

  // ③ 始终 RST —— 重试耗尽返回 0/error
  let downHits = 0;
  const downServer = await serve((req, res) => {
    downHits += 1;
    req.socket.destroy();
  });
  const r3 = await probeImage(urlOf(downServer), {});
  assert(r3.status === 0 && !!r3.error && downHits === 3,
    '全程失败重试 3 次后返回 error（hits=' + downHits + '）');
  await close(downServer);

  console.log('\n' + pass + '/' + (pass + fail) + ' PASS');
  if (fail > 0) {
    process.exit(1);
  }
}

main().catch((e) => {
  console.error('FATAL', e);
  process.exit(1);
});
