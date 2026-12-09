// bika.js 全链路模拟测试（PC）：mock mochen.http/prefs 复刻设备端行为
// - http: node https + 自定义 lookup（等价 rcp StaticDnsRule：SNI/Host=域名，连 opts.resolve.ip）
// - prefs: 内存版
// 装载方式与沙箱一致：new Function('mochen', code + ';return source')
'use strict';
const fs = require('fs');
const path = require('path');
const https = require('https');
const http = require('http');

function requestOnce(method, url, body, headers, opts) {
  return new Promise((resolve, reject) => {
    const u = new URL(url);
    const isHttps = u.protocol === 'https:';
    const mod = isHttps ? https : http;
    const options = {
      hostname: u.hostname,
      port: u.port || (isHttps ? 443 : 80),
      path: u.pathname + u.search,
      method: method,
      headers: headers || {},
      timeout: 20000
    };
    if (isHttps) {
      options.servername = u.hostname; // SNI = 域名
      if (opts && opts.resolve && opts.resolve.host === u.hostname) {
        // 静态 DNS：域名 → 固定 IP（等价 rcp dnsRules / curl --resolve）
        options.lookup = (hostname, lopts, cb) => {
          cb(null, [{ address: opts.resolve.ip, family: 4 }]);
        };
      }
    }
    const req = mod.request(options, (res) => {
      const chunks = [];
      res.on('data', (c) => chunks.push(c));
      res.on('end', () => {
        const raw = Buffer.concat(chunks);
        let bodyStr = raw.toString('utf8');
        const enc = (res.headers['content-encoding'] || '').toLowerCase();
        if (enc === 'gzip') {
          bodyStr = require('zlib').gunzipSync(raw).toString('utf8');
        } else if (enc === 'deflate') {
          bodyStr = require('zlib').inflateSync(raw).toString('utf8');
        }
        resolve({ status: res.statusCode, body: bodyStr, headers: res.headers });
      });
    });
    req.on('timeout', () => req.destroy(new Error('timeout ' + url)));
    req.on('error', reject);
    if (body) req.write(body);
    req.end();
  });
}

const mem = {};
const mochen = {
  http: {
    get: (url, headers, opts) => requestOnce('GET', url, null, headers, opts),
    post: (url, body, headers, opts) => requestOnce('POST', url, body, headers, opts)
  },
  prefs: {
    get: (key, def) => Promise.resolve(key in mem ? mem[key] : def),
    set: (key, value) => { mem[key] = value; return Promise.resolve(); }
  },
  log: (msg) => console.log('[mochen]', msg)
};

const code = fs.readFileSync('E:\\HW\\Mohen\\mohen-plugins\\plugins\\bika.js', 'utf8');
const factory = new Function('mochen', code + '\n;return source;');
const source = factory(mochen);

async function main() {
  if (process.env.BIKA_USER && process.env.BIKA_PASS) {
    mem.username = process.env.BIKA_USER;
    mem.password = process.env.BIKA_PASS;
  }

  console.log('== meta ==');
  console.log(JSON.stringify(source.meta()));

  console.log('== reqHeaders ==');
  console.log(JSON.stringify(source.reqHeaders()));

  console.log('== prefsSchema ==');
  console.log(JSON.stringify(source.prefsSchema()));

  console.log('== fetchPopularManga(1) — 无账号预期登录配置报错 ==');
  try {
    const r = await source.fetchPopularManga(1);
    console.log('mangas:', r.mangas.length, 'hasNext:', r.hasNextPage);
    console.log(JSON.stringify(r.mangas.slice(0, 3), null, 1));
  } catch (e) {
    console.log('EXPECTED ERROR:', e.message);
  }

  if (process.argv[2] && process.argv[3]) {
    mem.username = process.argv[2];
    mem.password = process.argv[3];
    console.log('== 有账号：fetchPopularManga(1) ==');
    const r = await source.fetchPopularManga(1);
    console.log('mangas:', r.mangas.length, 'hasNext:', r.hasNextPage);
    console.log(JSON.stringify(r.mangas.slice(0, 2), null, 1));

    console.log('== fetchLatestUpdates(1) ==');
    const r2 = await source.fetchLatestUpdates(1);
    console.log('mangas:', r2.mangas.length, 'hasNext:', r2.hasNextPage);

    console.log('== fetchSearchManga(1, "吞噬星空") ==');
    const r3 = await source.fetchSearchManga(1, '吞噬星空');
    console.log('mangas:', r3.mangas.length, 'hasNext:', r3.hasNextPage);
    console.log(JSON.stringify(r3.mangas.slice(0, 3), null, 1));

    if (r3.mangas.length) {
      console.log('== fetchMangaDetails ==');
      const d = await source.fetchMangaDetails(r3.mangas[0]);
      console.log(JSON.stringify(d, null, 1).substring(0, 600));

      console.log('== fetchChapterList ==');
      const chs = await source.fetchChapterList(r3.mangas[0]);
      console.log('chapters:', chs.length);
      console.log(JSON.stringify(chs.slice(0, 3), null, 1));

      console.log('== fetchPageList ==');
      const pages = await source.fetchPageList(chs[0]);
      console.log('pages:', pages.length);
      console.log(JSON.stringify(pages.slice(0, 2), null, 1));
    }
  }
  console.log('DONE');
}

main().catch((e) => { console.error('FATAL:', e); process.exit(1); });
