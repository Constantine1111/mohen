/**
 * 哔咔漫画 (PicACG / picaapi.picacomic.com) — 墨痕 v0.8 首个登录制源插件
 * 契约来源：keiyoushi Picacomic 扩展 (eu.kanade.tachiyomi.extension.zh.picacomic
 * v1.6.15, Picacomic.kt / Dto.kt / ChannelDns.kt) + PC 实测（bika_probe3）：
 *  - 官方 App 通道：GET http://68.183.234.72/init → addresses[0] 为当前可用分流 IP；
 *    公共 DNS 对 picaapi.picacomic.com 被污染/失效，直连域名不可用
 *  - 本插件用 mochen.http 的 opts.resolve（原生 rcp 静态 DNS）把
 *    picaapi.picacomic.com 固定解析到分流 IP（SNI/Host 仍为域名，证书校验正常），
 *    等价官方 OkHttp ChannelDns，不改系统网络
 *  - 签名：raw = (path + time + nonce + method + apiKey).toLowerCase()，
 *    path 为 URL 中域名之后的部分（无前导斜杠、含 query），
 *    HMAC-SHA256(key=内置密钥, msg=raw).hexdigest()（小写 hex）
 *  - 登录：POST auth/sign-in {"email":用户名,"password":密码} → data.token
 *    （键名 email 但值是用户名）；token 缓存于 mochen.prefs，401 时强制重登一次
 *  - 人气: GET comics?page=N&s=dd；最新: GET comics/random（随机单页）；
 *    搜索: 空 q 走 comics?page=N&s=dd，有 q 走 POST comics/advanced-search?page=N
 *    {"keyword","sort":"dd"}；详情: GET comics/{id}；
 *    章节: GET comics/{id}/eps?page=N（翻页）；页图: GET comics/{id}/order/{order}/pages?page=N（翻页）
 *  - 图片: {fileServer}/static/{path}；响应统一 {code,message,data}，code 200 成功
 * v2（对齐 Mihon 扩展设置）：
 *  - 图片质量 image-quality 头可配（原图 original / 低 low / 中 medium / 高 high）
 *  - 分流 app-channel 头可配（1=系统 DNS 直连域名；2=init 取分流 IP 后 rcp 静态 DNS
 *    直连，等价 ChannelDns；官方 App 登录时选的路线即此 channel）
 *  - 分流 init 地址可自定义（默认 http://68.183.234.72/init）
 *  - 屏蔽词列表：按分类/标签过滤列表（词间逗号分隔，匹配 tags 优先、无 tags 用 categories）
 * v3（v0.9.1 图片修复）：
 *  - 新增 imageResolve(host)：原生图片通道动态 DNS 路由——storage-b/img.picacomic.com
 *    等 *.picacomic.com 主机（含封面 imgproxy 301 跨主机重定向）统一走分流 IP
 *    （rcp DynamicDnsRule 回调，endswith 匹配，等价 .kt ChannelDns 的
 *    endsWith("picacomic.com")）；此前图片 URL 直连域名，DNS 被污染 → 封面/页图全挂
 * v4（v0.9.2 筛选标签系统，对齐 .kt SortFilter/CategoryFilter）：
 *  - 新增 fetchFilterList()：分类（GET categories 动态拉取，会话缓存）+
 *    排序（dd 新到旧 / da 旧到新 / ld 最多喜欢 / vd 最多观看）
 *  - 列表方法带 filters 参数：popular/search 拼 c=分类&s=排序，
 *    advanced-search body 加 categories 数组；老宿主/无 filters 调用零影响
 * v5（v0.9.3 筛选对齐 .kt Filters.kt 全量修正，v4 三处偏差修复）：
 *  - fetchFilterList() 改为全静态硬编码（v4 动态 GET categories 需登录 token，
 *    未登录/登录失败 → 筛选栏直接不出现；.kt Filters.kt 本就是静态 40 分类）
 *  - 补齐 .kt 另两个筛选器：榜单 RankFilter（无/24小时/7天/30天 →
 *    comics/leaderboard?tt=X&ct=VC）+ 收藏列表 FavouriteFilter（checkbox →
 *    GET users/favourite?page=N&s=sort）
 *  - 筛选只作用于 fetchSearchManga（对齐 Mihon：popular 固定 s=dd、latest 固定
 *    random；应用筛选 = 宿主切 Search listing）
 *  - advanced-search body 只带 {keyword, sort}（v4 擅加 categories 数组，
 *    .kt PicaSearchPayload 只有 keyword+sort）
 * 账号配置：源管理 → 哔咔漫画 → 设置（见 prefsSchema）。
 */

/* ===== 纯 JS SHA-256 / HMAC-SHA256（无依赖，沙箱可用） ===== */

var K256 = [
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
];

function utf8Bytes(str) {
  var out = [];
  for (var i = 0; i < str.length; i++) {
    var c = str.charCodeAt(i);
    if (c < 0x80) {
      out.push(c);
    } else if (c < 0x800) {
      out.push(0xC0 | (c >> 6), 0x80 | (c & 63));
    } else if (c >= 0xD800 && c <= 0xDBFF && i + 1 < str.length &&
      str.charCodeAt(i + 1) >= 0xDC00 && str.charCodeAt(i + 1) <= 0xDFFF) {
      var cp = 0x10000 + ((c - 0xD800) << 10) + (str.charCodeAt(i + 1) - 0xDC00);
      out.push(0xF0 | (cp >> 18), 0x80 | ((cp >> 12) & 63), 0x80 | ((cp >> 6) & 63), 0x80 | (cp & 63));
      i++;
    } else {
      out.push(0xE0 | (c >> 12), 0x80 | ((c >> 6) & 63), 0x80 | (c & 63));
    }
  }
  return out;
}

function sha256Bytes(bytes) {
  var h0 = 0x6a09e667, h1 = 0xbb67ae85, h2 = 0x3c6ef372, h3 = 0xa54ff53a;
  var h4 = 0x510e527f, h5 = 0x9b05688c, h6 = 0x1f83d9ab, h7 = 0x5be0cd19;
  var len = bytes.length;
  var padded = bytes.slice();
  padded.push(0x80);
  while (padded.length % 64 !== 56) {
    padded.push(0);
  }
  var bitLen = len * 8;
  var hi = Math.floor(bitLen / 0x100000000);
  var lo = bitLen >>> 0;
  padded.push((hi >>> 24) & 255, (hi >>> 16) & 255, (hi >>> 8) & 255, hi & 255,
    (lo >>> 24) & 255, (lo >>> 16) & 255, (lo >>> 8) & 255, lo & 255);
  var w = new Array(64);
  for (var i = 0; i < padded.length; i += 64) {
    for (var t = 0; t < 16; t++) {
      w[t] = ((padded[i + t * 4] << 24) | (padded[i + t * 4 + 1] << 16) |
        (padded[i + t * 4 + 2] << 8) | padded[i + t * 4 + 3]) >>> 0;
    }
    for (var t2 = 16; t2 < 64; t2++) {
      var x = w[t2 - 15], y = w[t2 - 2];
      var s0 = ((x >>> 7) | (x << 25)) ^ ((x >>> 18) | (x << 14)) ^ (x >>> 3);
      var s1 = ((y >>> 17) | (y << 15)) ^ ((y >>> 19) | (y << 13)) ^ (y >>> 10);
      w[t2] = (w[t2 - 16] + s0 + w[t2 - 7] + s1) >>> 0;
    }
    var a = h0, b = h1, c = h2, d = h3, e = h4, f = h5, g = h6, hh = h7;
    for (var t3 = 0; t3 < 64; t3++) {
      var u1 = ((e >>> 6) | (e << 26)) ^ ((e >>> 11) | (e << 21)) ^ ((e >>> 25) | (e << 7));
      var ch = (e & f) ^ (~e & g);
      var v1 = (hh + u1 + ch + K256[t3] + w[t3]) >>> 0;
      var u0 = ((a >>> 2) | (a << 30)) ^ ((a >>> 13) | (a << 19)) ^ ((a >>> 22) | (a << 10));
      var maj = (a & b) ^ (a & c) ^ (b & c);
      var v2 = (u0 + maj) >>> 0;
      hh = g; g = f; f = e; e = (d + v1) >>> 0; d = c; c = b; b = a; a = (v1 + v2) >>> 0;
    }
    h0 = (h0 + a) >>> 0; h1 = (h1 + b) >>> 0; h2 = (h2 + c) >>> 0; h3 = (h3 + d) >>> 0;
    h4 = (h4 + e) >>> 0; h5 = (h5 + f) >>> 0; h6 = (h6 + g) >>> 0; h7 = (h7 + hh) >>> 0;
  }
  var out = [];
  var hs = [h0, h1, h2, h3, h4, h5, h6, h7];
  for (var j = 0; j < 8; j++) {
    out.push((hs[j] >>> 24) & 255, (hs[j] >>> 16) & 255, (hs[j] >>> 8) & 255, hs[j] & 255);
  }
  return out;
}

function hmacSha256Bytes(keyBytes, msgBytes) {
  var key = keyBytes.slice();
  if (key.length > 64) {
    key = sha256Bytes(key);
  }
  while (key.length < 64) {
    key.push(0);
  }
  var iKey = [], oKey = [];
  for (var i = 0; i < 64; i++) {
    iKey.push(key[i] ^ 0x36);
    oKey.push(key[i] ^ 0x5c);
  }
  return sha256Bytes(oKey.concat(sha256Bytes(iKey.concat(msgBytes))));
}

function bytesToHex(bytes) {
  var s = '';
  for (var i = 0; i < bytes.length; i++) {
    s += (bytes[i] < 16 ? '0' : '') + bytes[i].toString(16);
  }
  return s;
}

function hmacSha256Hex(keyStr, msgStr) {
  return bytesToHex(hmacSha256Bytes(utf8Bytes(keyStr), utf8Bytes(msgStr)));
}

/* ===== 哔咔协议 ===== */

var API_HOST = 'picaapi.picacomic.com';
var API_BASE = 'https://' + API_HOST;
var INIT_URL = 'http://68.183.234.72/init';
var API_KEY = 'C69BAF41DA5ABD1FFEDC6D2FEA56B';
var SECRET_KEY = '~d}$Q7$eIni=V)9\\RK/P.RM4;9[7|@/CA}b~OW!3?EV`:<>M7pddUBL5n|0/*Cn';

var state = { ip: '', token: '', initPromise: null, loginPromise: null };

function noop() {
}

/** prefs 读取（空值归一为 def） */
function prefsGetString(key, def) {
  return mochen.prefs.get(key, def).then(function (v) {
    return (v === undefined || v === null || v === '') ? def : String(v);
  });
}

/** 每请求动态读：图片质量 + 分流（UI 保存后即时生效） */
function readReqCfg() {
  return prefsGetString('imageQuality', 'original').then(function (q) {
    return prefsGetString('channel', '2').then(function (ch) {
      return { quality: q, channel: ch };
    });
  });
}

function nonce32() {
  var chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';
  var s = '';
  for (var i = 0; i < 32; i++) {
    s += chars.charAt(Math.floor(Math.random() * chars.length));
  }
  return s;
}

/** 分流 IP：init 一次（会话内缓存 + prefs 兜底缓存；init 地址可自定义） */
function ensureIp() {
  if (state.ip) {
    return Promise.resolve(state.ip);
  }
  if (state.initPromise) {
    return state.initPromise;
  }
  state.initPromise = prefsGetString('initUrl', INIT_URL).then(function (initUrl) {
    return mochen.http.get(initUrl, { 'User-Agent': 'okhttp/3.8.1' })
      .then(function (r) {
        var doc = null;
        try {
          doc = JSON.parse(r.body);
        } catch (e) {
          doc = null;
        }
        var addr = doc && doc.addresses && doc.addresses[0];
        if (!addr) {
          throw new Error('哔咔分流地址获取失败（init HTTP ' + r.status + '）');
        }
        state.ip = addr;
        mochen.prefs.set('channelIp', addr).then(noop, noop);
        mochen.log('分流 IP: ' + addr);
        return addr;
      }, function (e) {
        return mochen.prefs.get('channelIp', '').then(function (cached) {
          if (cached) {
            state.ip = cached;
            mochen.log('init 失败，用缓存分流 IP: ' + cached + ' (' + (e && e.message) + ')');
            return cached;
          }
          throw new Error('哔咔分流不可达：' + (e && e.message));
        });
      });
  });
  return state.initPromise;
}

/** 登录（单飞去重；成功写 prefs） */
function doLogin() {
  return mochen.prefs.get('username', '').then(function (user) {
    return mochen.prefs.get('password', '').then(function (pass) {
      if (!user || !pass) {
        throw new Error('未配置哔咔账号：请到「源管理 → 哔咔漫画 → 设置」填写用户名和密码');
      }
      return rawRequest('POST', 'auth/sign-in', { email: user, password: pass })
        .then(function (r) {
          var data = (r.doc && r.doc.data) || {};
          var t = data.token;
          if (r.status !== 200 || !t) {
            var msg = (r.doc && r.doc.message) || '';
            throw new Error('哔咔登录失败 HTTP ' + r.status +
              (msg ? '：' + msg : '（检查用户名/密码）'));
          }
          state.token = t;
          mochen.prefs.set('token', t).then(noop, noop);
          mochen.log('登录成功');
          return t;
        });
    });
  });
}

function ensureToken(force) {
  if (!force && state.token) {
    return Promise.resolve(state.token);
  }
  if (!state.loginPromise) {
    state.loginPromise = doLogin().then(function (t) {
      state.loginPromise = null;
      return t;
    }, function (e) {
      state.loginPromise = null;
      throw e;
    });
  }
  return state.loginPromise;
}

/** 签名 + 分流直连的原始请求（无自动登录）；path 无前导斜杠、含 query。
 *  分流 2：ensureIp 后 opts.resolve 静态 DNS 直连（等价 ChannelDns）；
 *  分流 1：不带 resolve，走系统 DNS 直连域名（对齐 Mihon「分流1」）。 */
function rawRequest(method, path, bodyObj) {
  return readReqCfg().then(function (cfg) {
    var routed = cfg.channel === '1'
      ? Promise.resolve(null)
      : ensureIp().then(function (ip) {
        return { resolve: { host: API_HOST, ip: ip, port: 443 } };
      });
    return routed.then(function (opts) {
      var url = API_BASE + '/' + path;
      var time = String(Math.floor(Date.now() / 1000));
      var nonce = nonce32();
      var raw = (path + time + nonce + method + API_KEY).toLowerCase();
      var headers = {
        'api-key': API_KEY,
        'app-channel': cfg.channel,
        'app-version': '2.2.1.3.3.4',
        'app-uuid': 'defaultUuid',
        'app-platform': 'android',
        'app-build-version': '44',
        'User-Agent': 'okhttp/3.8.1',
        'accept': 'application/vnd.picacomic.com.v1+json',
        'image-quality': cfg.quality,
        'Content-Type': 'application/json; charset=UTF-8',
        'time': time,
        'nonce': nonce,
        'signature': hmacSha256Hex(SECRET_KEY, raw),
        'authorization': state.token || ''
      };
      var p = (method === 'GET')
        ? mochen.http.get(url, headers, opts)
        : mochen.http.post(url, JSON.stringify(bodyObj || {}), headers, opts);
      return p.then(function (r) {
        var doc = null;
        try {
          doc = JSON.parse(r.body);
        } catch (e) {
          doc = null;
        }
        return { status: r.status, doc: doc };
      });
    });
  });
}

/** 带 token + 401 重登的 API 调用，成功返回 data */
function apiCall(method, path, bodyObj, retried) {
  return ensureToken(false).then(function () {
    return rawRequest(method, path, bodyObj);
  }).then(function (r) {
    if (r.status === 401 && !retried) {
      state.token = '';
      return ensureToken(true).then(function () {
        return apiCall(method, path, bodyObj, true);
      });
    }
    if (!r.doc) {
      throw new Error('哔咔响应解析失败（HTTP ' + r.status + '）');
    }
    if (r.status !== 200 || r.doc.code !== 200) {
      var em = r.doc.message ? ('：' + r.doc.message) : '';
      throw new Error('哔咔 API ' + r.status + '/' + r.doc.code + em);
    }
    return r.doc.data;
  });
}

/* ===== 数据映射 ===== */

function imageUrlOf(img) {
  if (!img || !img.fileServer || !img.path) {
    return '';
  }
  return img.fileServer + '/static/' + img.path;
}

/** 屏蔽词（逗号/中文逗号分隔，小写归一） */
function readBlocklist() {
  return mochen.prefs.get('blocklist', '').then(function (raw) {
    var parts = String(raw || '').split(/[,，]/);
    var words = [];
    for (var i = 0; i < parts.length; i++) {
      var w = parts[i].trim().toLowerCase();
      if (w) {
        words.push(w);
      }
    }
    return words;
  });
}

/** 对齐 .kt：genres = tags 优先、无 tags 用 categories */
function hitBlocklist(comic, words) {
  if (!words || !words.length) {
    return false;
  }
  var genres = (comic.tags && comic.tags.length ? comic.tags : comic.categories) || [];
  for (var i = 0; i < genres.length; i++) {
    var g = String(genres[i] || '').trim().toLowerCase();
    if (g && words.indexOf(g) >= 0) {
      return true;
    }
  }
  return false;
}

function comicToManga(it) {
  return {
    url: API_BASE + '/comics/' + (it._id || ''),
    title: it.title || '',
    thumbnailUrl: imageUrlOf(it.thumb)
  };
}

function idOfManga(manga) {
  var url = (manga && manga.url) || '';
  var mark = '/comics/';
  var at = url.indexOf(mark);
  var id = at >= 0 ? url.substring(at + mark.length) : url;
  var slash = id.indexOf('/');
  return slash >= 0 ? id.substring(0, slash) : id;
}

function parseComicsPage(data, page, words) {
  var comics = (data && data.comics) || {};
  var docs = comics.docs || [];
  var out = [];
  for (var i = 0; i < docs.length; i++) {
    if (docs[i]._id && !hitBlocklist(docs[i], words || [])) {
      out.push(comicToManga(docs[i]));
    }
  }
  var cur = comics.page || page;
  var total = comics.pages || 0;
  return { mangas: out, hasNextPage: cur < total };
}

/** 数组型响应（comics/random、comics/leaderboard）：data.comics 为裸数组 */
function parseComicArray(arr, words, hasNextPage) {
  var out = [];
  for (var i = 0; i < arr.length; i++) {
    if (arr[i]._id && !hitBlocklist(arr[i], words || [])) {
      out.push(comicToManga(arr[i]));
    }
  }
  return { mangas: out, hasNextPage: hasNextPage };
}

/** 顺序翻页采集（eps/pages 共用：第 1 页结果带上后续页） */
function collectPaged(firstData, fetchPage) {
  var info = firstData;
  var acc = (info.docs || []).slice();
  var pages = info.pages || 1;
  var seq = Promise.resolve(acc);
  for (var pg = 2; pg <= pages; pg++) {
    (function (pgNum) {
      seq = seq.then(function (list) {
        return fetchPage(pgNum).then(function (d) {
          return list.concat((d && d.docs) || []);
        });
      });
    })(pg);
  }
  return seq;
}

/* ===== 插件契约 ===== */

var source = {
  meta: function () {
    return { id: 200008, name: '哔咔漫画', lang: 'zh', version: 5 };
  },

  reqHeaders: function () {
    return { 'User-Agent': 'okhttp/3.8.1' };
  },

  /** v3 图片动态 DNS 路由：*.picacomic.com（含重定向跨主机）统一走分流 IP。
   *  分流 2 时返回 {hostSuffix, ip}，原生图片通道经 rcp DynamicDnsRule 下载；
   *  分流 1 / 非哔咔主机返回 null（常规直连）。 */
  imageResolve: function (host) {
    if (!host || host.indexOf('picacomic.com') < 0) {
      return Promise.resolve(null);
    }
    return prefsGetString('channel', '2').then(function (ch) {
      if (ch !== '2') {
        return null;
      }
      return ensureIp().then(function (ip) {
        mochen.log('图片路由: *.' + 'picacomic.com -> ' + ip + ' (host=' + host + ')');
        return { hostSuffix: 'picacomic.com', ip: ip };
      });
    }).catch(function () {
      return null;
    });
  },

  /** 源设置字段（源管理页渲染编辑 UI；mochen.prefs 同一存储）。
   *  v2 对齐 Mihon：图片质量/分流/分流地址/屏蔽词。 */
  prefsSchema: function () {
    return [
      { key: 'username', title: '用户名', type: 'string' },
      { key: 'password', title: '密码', type: 'password' },
      {
        key: 'imageQuality', title: '图片质量', type: 'select', def: 'original',
        options: [
          { label: '原图', value: 'original' },
          { label: '低', value: 'low' },
          { label: '中', value: 'medium' },
          { label: '高', value: 'high' }
        ]
      },
      {
        key: 'channel', title: '分流', type: 'select', def: '2',
        hint: '1=系统 DNS 直连域名（国内网络通常不可用）；2=官方 init 取分流 IP 直连',
        options: [
          { label: '1', value: '1' },
          { label: '2', value: '2' }
        ]
      },
      {
        key: 'initUrl', title: '分流 init 地址', type: 'string', def: 'http://68.183.234.72/init',
        hint: '自定义获取分流 2 目标地址；留空用默认'
      },
      {
        key: 'blocklist', title: '屏蔽词列表', type: 'string',
        hint: '按分类/标签过滤列表漫画，词间用逗号分隔'
      }
    ];
  },

  /** v5 源筛选器声明：全静态硬编码（对齐 .kt Filters.kt 四筛选器，无需登录）。
   *  排序 SortFilter / 类型 CategoryFilter / 榜单 RankFilter / 收藏列表 FavouriteFilter */
  fetchFilterList: function () {
    var categories = [
      '大家都在看', '牛牛不哭', '那年今天', '官方都在看',
      '嗶咔漢化', '全彩', '長篇', '同人', '短篇', '圓神領域',
      '碧藍幻想', 'CG雜圖', '純愛', '百合花園', '後宮閃光', '單行本', '姐姐系',
      '妹妹系', 'SM', '人妻', 'NTR', '強暴',
      '艦隊收藏', 'Love Live', 'SAO 刀劍神域', 'Fate',
      '東方', '禁書目錄', 'Cosplay',
      '英語 ENG', '生肉', '性轉換', '足の恋', '非人類',
      '耽美花園', '偽娘哲學', '扶他樂園', '重口地帶', '歐美', 'WEBTOON'
    ];
    var catOptions = [{ label: '全部', value: '' }];
    for (var i = 0; i < categories.length; i++) {
      catOptions.push({ label: categories[i], value: categories[i] });
    }
    return Promise.resolve([
      {
        type: 'select', key: 'sort', title: '排序', def: 'dd',
        options: [
          { label: '新到旧', value: 'dd' },
          { label: '旧到新', value: 'da' },
          { label: '最多爱心', value: 'ld' },
          { label: '最多绅士指名', value: 'vd' }
        ]
      },
      {
        type: 'select', key: 'category', title: '类型', def: '', options: catOptions
      },
      {
        type: 'select', key: 'rank', title: '榜单', def: '',
        options: [
          { label: '无', value: '' },
          { label: '过去24小时最热门', value: 'H24' },
          { label: '过去7天最热门', value: 'D7' },
          { label: '过去30天最热门', value: 'D30' }
        ]
      },
      {
        type: 'checkbox', key: 'favourite', title: '收藏列表', def: false
      }
    ]);
  },

  /** 人气（对齐 .kt getPopularMangaList：固定 s=dd，不受筛选影响） */
  fetchPopularManga: function (page) {
    return readBlocklist().then(function (words) {
      return apiCall('GET', 'comics?page=' + page + '&s=dd')
        .then(function (data) {
          return parseComicsPage(data, page, words);
        });
    });
  },

  /** 最新（对齐 .kt getLatestMangaList：随机单页，不受筛选影响） */
  fetchLatestUpdates: function (page) {
    return readBlocklist().then(function (words) {
      return apiCall('GET', 'comics/random').then(function (data) {
        return parseComicArray((data && data.comics) || [], words, true);
      });
    });
  },

  /** 搜索 + 筛选（对齐 .kt getSearchMangaList 全量分支）：
   *  收藏列表(checkbox) → GET users/favourite?page&s（翻页）；
   *  榜单(select) → GET comics/leaderboard?tt=X&ct=VC（单页）；
   *  空 q → GET comics?page&s[&c=分类]（翻页）；
   *  有 q → POST comics/advanced-search?page {"keyword","sort"}（翻页） */
  fetchSearchManga: function (page, query, filters) {
    var q = (query || '').trim();
    var f = filters || {};
    var sort = f.sort || 'dd';
    return readBlocklist().then(function (words) {
      if (f.favourite === true) {
        return apiCall('GET', 'users/favourite?page=' + page + '&s=' + encodeURIComponent(sort))
          .then(function (data) {
            return parseComicsPage(data, page, words);
          });
      }
      if (f.rank) {
        return apiCall('GET', 'comics/leaderboard?tt=' + encodeURIComponent(f.rank) + '&ct=VC')
          .then(function (data) {
            return parseComicArray((data && data.comics) || [], words, false);
          });
      }
      if (!q) {
        var path = 'comics?page=' + page + '&s=' + encodeURIComponent(sort);
        if (f.category) {
          path += '&c=' + encodeURIComponent(f.category);
        }
        return apiCall('GET', path)
          .then(function (data) {
            return parseComicsPage(data, page, words);
          });
      }
      return apiCall('POST', 'comics/advanced-search?page=' + page,
        { keyword: q, sort: sort }).then(function (data) {
        return parseComicsPage(data, page, words);
      });
    });
  },

  fetchMangaDetails: function (manga) {
    var id = idOfManga(manga);
    return apiCall('GET', 'comics/' + id).then(function (data) {
      var c = (data && data.comic) || {};
      var genres = (c.tags && c.tags.length ? c.tags : c.categories) || [];
      return {
        url: API_BASE + '/comics/' + id,
        title: c.title || manga.title || '',
        author: c.author || '',
        artist: c.artist || '',
        description: c.description || '',
        genre: genres,
        status: c.finished ? 2 : 1,
        thumbnailUrl: imageUrlOf(c.thumb) || manga.thumbnailUrl || ''
      };
    });
  },

  fetchChapterList: function (manga) {
    var id = idOfManga(manga);
    return apiCall('GET', 'comics/' + id + '/eps?page=1').then(function (data) {
      return collectPaged((data && data.eps) || {}, function (pg) {
        return apiCall('GET', 'comics/' + id + '/eps?page=' + pg)
          .then(function (d) {
            return d && d.eps;
          });
      }).then(function (docs) {
        var out = [];
        for (var i = 0; i < docs.length; i++) {
          var e = docs[i];
          out.push({
            url: API_BASE + '/comics/' + id + '/order/' + e.order,
            name: e.title || ('第 ' + e.order + ' 话'),
            chapterNumber: typeof e.order === 'number' ? e.order : 0,
            dateUpload: e.updated_at ? (Date.parse(e.updated_at) || 0) : 0
          });
        }
        return out;
      });
    });
  },

  fetchPageList: function (chapter) {
    var url = (chapter && chapter.url) || '';
    var path = url.indexOf(API_BASE + '/') === 0
      ? url.substring(API_BASE.length + 1) : url;
    return apiCall('GET', path + '/pages?page=1').then(function (data) {
      return collectPaged((data && data.pages) || {}, function (pg) {
        return apiCall('GET', path + '/pages?page=' + pg).then(function (d) {
          return d && d.pages;
        });
      }).then(function (docs) {
        var out = [];
        for (var i = 0; i < docs.length; i++) {
          var m = docs[i] && docs[i].media;
          out.push({
            index: i,
            url: url + '#' + i,
            imageUrl: imageUrlOf(m)
          });
        }
        return out;
      });
    });
  },

  fetchPageImage: function (chapter, page) {
    return Promise.resolve({ imageUrl: (page && page.imageUrl) || '' });
  }
};
