/**
 * 杂志迷 (zazhimi.net) — 墨痕 JS 插件（日本杂志扫图站，一期杂志=一部作品，仅一章）
 * 契约来源：keiyoushi/extensions-source zh/zazhimi (Zazhimi.kt) + PC 全链路实测。
 *  - API: https://android2026.zazhimi.net/api，UA: ZaZhiMi_6.0.0（专用 UA，浏览器 UA 会被拒）
 *  - 人气=最新: index.php?p={page}&s=20 → new[]（20 条/页，p 翻页实测有效）
 *  - 搜索: search.php?k={q}&p={page} → magazine[]（10 条/页）
 *  - 章节: 每期唯一一章；页面: show.php?a={magId} → content[]（整本页图，实测 195 页一次带回）
 *  - 图片 URL 含空格/非 ASCII（img2020.zazhimi.net/aazzmpic/2701/LDK the Beauty .../001.jpg），
 *    必须逐路径段 encodeURIComponent，否则请求行非法
 *  - 搜索结果无封面，用 magDate 目录拼首页缩略图兜底（aazzmpic-l）
 *  - 无 CF，GET 可直连
 * v2（v0.9.3 筛选，对齐 .kt Filters.kt）：
 *  - fetchFilterList() 静态声明：Header「筛选条件（搜索关键字时无效）」+
 *    分类 TypeFilter（女装服饰6/美妆美发8/时尚男士9/娱乐明星10/手工制作127/居家生活168，
 *    .kt 默认首项）+ 品牌 BrandFilter（全部''/36/48/51/53/65/84/109/121/149/155/178/
 *    214/357/361/386/395/400/349，.kt 静态 19 项）
 *  - fetchSearchManga 接 filters：空关键词 → lists.php?c={分类}&m={品牌}&p=&s=20
 *    （magazine[]，实测 20 条/页）；有关键词 → search.php?k=&p=&s=20（筛选无效）
 */

var API = 'https://android2026.zazhimi.net/api';
var UA = 'ZaZhiMi_6.0.0';
var THUMB_HOST = 'https://img2020.zazhimi.net/aazzmpic-l/';

function sleep(ms) {
  return new Promise(function (r) {
    setTimeout(r, ms);
  });
}

/** 请求节流：>=300ms 间隔（队列化） */
var REQ_INTERVAL = 300;
var lastReqAt = 0;
var httpQueue = Promise.resolve();
function throttledRequest(fn) {
  var run = function () {
    var wait = Math.max(0, lastReqAt + REQ_INTERVAL - Date.now());
    return sleep(wait).then(function () {
      lastReqAt = Date.now();
      return fn();
    });
  };
  var p = httpQueue.then(run, run);
  httpQueue = p.catch(function () {});
  return p;
}

/** 图片 URL 逐路径段编码（保留 scheme/host/query），处理空格与非 ASCII */
function encodeImgUrl(u) {
  if (!u) {
    return '';
  }
  var s = String(u);
  var qi = s.indexOf('?');
  var query = '';
  var path = s;
  if (qi >= 0) {
    query = s.substring(qi);
    path = s.substring(0, qi);
  }
  var head = '';
  var rest = path;
  var si = rest.indexOf('://');
  if (si >= 0) {
    head = rest.substring(0, si + 3);
    rest = rest.substring(si + 3);
  }
  var slash = rest.indexOf('/');
  var host = slash >= 0 ? rest.substring(0, slash) : rest;
  var tail = slash >= 0 ? rest.substring(slash) : '';
  var segs = tail.split('/');
  var out = [];
  for (var i = 0; i < segs.length; i++) {
    out.push(encodeURIComponent(segs[i]));
  }
  return head + host + out.join('/') + query.replace(/ /g, '%20');
}

/** 阅读页图片缓存（10 分钟） */
var pageListCache = {};

var source = {
  meta: function () {
    return { id: 200006, name: '杂志迷', lang: 'zh', version: 2 };
  },

  /** v2 筛选器声明（对齐 .kt Filters.kt：Header + TypeFilter + BrandFilter，全静态） */
  fetchFilterList: function () {
    return Promise.resolve([
      { type: 'header', key: '', title: '筛选条件（搜索关键字时无效）' },
      {
        type: 'select', key: 'type', title: '分类', def: '6',
        options: [
          { label: '女装服饰', value: '6' },
          { label: '美妆美发', value: '8' },
          { label: '时尚男士', value: '9' },
          { label: '娱乐明星', value: '10' },
          { label: '手工制作', value: '127' },
          { label: '居家生活', value: '168' }
        ]
      },
      {
        type: 'select', key: 'brand', title: '品牌', def: '',
        options: [
          { label: '全部', value: '' },
          { label: 'BeasUp', value: '36' },
          { label: '美的', value: '48' },
          { label: 'VoCE', value: '51' },
          { label: 'MAQUIA', value: '53' },
          { label: 'nail venus', value: '65' },
          { label: 'ageha', value: '84' },
          { label: 'NAIL MAX', value: '109' },
          { label: 'Nail Up', value: '121' },
          { label: 'ar', value: '149' },
          { label: 'TOMOTOMO', value: '155' },
          { label: 'CHOKiCHOKi', value: '178' },
          { label: 'springヘア&ビューティー', value: '214' },
          { label: '美ST', value: '357' },
          { label: 'LDK the Beauty', value: '361' },
          { label: 'preppy', value: '386' },
          { label: 'Nail Ex', value: '395' },
          { label: 'HAIR MODE', value: '400' },
          { label: '其他美容美甲画册', value: '349' }
        ]
      }
    ]);
  },

  reqHeaders: function () {
    return { 'User-Agent': UA };
  },

  /** GET JSON + 瞬时错误退避重试（最多 3 次），全请求经节流队列 */
  http: function (url) {
    var self = this;
    var attempt = 0;
    function once() {
      return throttledRequest(function () {
        return mochen.http.get(url, self.reqHeaders());
      }).then(function (r) {
        if (r.status >= 200 && r.status < 400) {
          return r;
        }
        if (r.status >= 500 && attempt < 3) {
          attempt += 1;
          mochen.log('server ' + r.status + ' retry #' + attempt + ' ' + url);
          return sleep(attempt * 1000).then(once);
        }
        throw new Error('HTTP ' + r.status + ' ' + url);
      }, function (e) {
        if (attempt < 3) {
          attempt += 1;
          mochen.log('network error retry #' + attempt + ' ' + url + ': ' +
            String((e && e.message) || e));
          return sleep(attempt * 1000).then(once);
        }
        throw e;
      });
    }
    return once();
  },

  toManga: function (item) {
    var cover = item.magCover || '';
    if (!cover && item.magDate) {
      cover = THUMB_HOST + item.magDate + '001.jpg';
    }
    return {
      url: API + '/show.php?a=' + item.magId,
      title: item.magName || ('#' + item.magId),
      thumbnailUrl: encodeImgUrl(cover)
    };
  },

  fetchPopularManga: function (page) {
    var self = this;
    return this.http(API + '/index.php?p=' + page + '&s=20').then(function (r) {
      var raw = JSON.parse(r.body);
      var list = raw && raw.new ? raw.new : [];
      var out = [];
      for (var i = 0; i < list.length; i++) {
        out.push(self.toManga(list[i]));
      }
      mochen.log('index ok: ' + out.length + ' 条');
      return { mangas: out, hasNextPage: out.length >= 20 };
    });
  },

  /** index.php 即新刊列表，最新与人气体现在同一端点 */
  fetchLatestUpdates: function (page) {
    return this.fetchPopularManga(page);
  },

  /** v2 搜索 + 筛选（对齐 .kt getSearchMangaList）：
   *  空关键词 → lists.php?c={分类}&m={品牌}&p=&s=20（magazine[]）；
   *  有关键词 → search.php?k=&p=&s=20（筛选无效） */
  fetchSearchManga: function (page, query, filters) {
    var self = this;
    var q = String(query || '').trim();
    var url;
    if (q) {
      url = API + '/search.php?k=' + encodeURIComponent(q) + '&p=' + page + '&s=20';
    } else {
      var f = filters || {};
      url = API + '/lists.php?c=' + encodeURIComponent(f.type || '6') +
        '&m=' + encodeURIComponent(f.brand || '') + '&p=' + page + '&s=20';
    }
    return this.http(url).then(function (r) {
      var raw = JSON.parse(r.body);
      var list = raw && raw.magazine ? raw.magazine : [];
      var out = [];
      for (var i = 0; i < list.length; i++) {
        out.push(self.toManga(list[i]));
      }
      mochen.log('search ok(' + (q ? 'k=' + q : 'c=' + (filters && filters.type || '6') +
        '/m=' + (filters && filters.brand || '') + ')') + '): ' + out.length + ' 条');
      return { mangas: out, hasNextPage: out.length >= (q ? 10 : 20) };
    });
  },

  /** 期刊无更多元数据，沿用列表信息 */
  fetchMangaDetails: function (manga) {
    return Promise.resolve({
      url: manga.url,
      title: manga.title,
      author: '',
      artist: '',
      description: '日本杂志扫图，整期即一部作品，唯一章节内为全部页面。',
      genre: [],
      status: 2,
      thumbnailUrl: manga.thumbnailUrl || ''
    });
  },

  /** 每期唯一一章（章名=期名），页面数据在 fetchPageList 拉取 */
  fetchChapterList: function (manga) {
    return Promise.resolve([{
      url: manga.url,
      name: manga.title,
      dateUpload: 0,
      chapterNumber: 1
    }]);
  },

  fetchPageList: function (chapter) {
    var curl = String(chapter.url || '');
    var hit = pageListCache[curl];
    if (hit && Date.now() - hit.at < 600000) {
      return Promise.resolve(hit.pages);
    }
    var m = curl.match(/[?&]a=(\d+)/);
    if (!m) {
      return Promise.reject(new Error('章节地址缺少期刊号: ' + curl));
    }
    return this.http(API + '/show.php?a=' + m[1]).then(function (r) {
      var raw = JSON.parse(r.body);
      var list = raw && raw.content ? raw.content : [];
      var out = [];
      for (var i = 0; i < list.length; i++) {
        var pic = list[i] && list[i].magPic ? list[i].magPic : '';
        if (!pic) {
          continue;
        }
        out.push({
          index: out.length,
          url: curl,
          imageUrl: encodeImgUrl(pic)
        });
      }
      if (out.length === 0) {
        throw new Error('期刊页面为空: ' + curl);
      }
      pageListCache[curl] = { pages: out, at: Date.now() };
      mochen.log('pages ok: ' + out.length + ' 页（整期一次带回）');
      return out;
    });
  },

  /** 图片已在 fetchPageList 全量带回；此处直接回缓存（阅读器逐页调用） */
  fetchPageImage: function (chapter, page) {
    var curl = String((chapter && chapter.url) || '');
    var hit = pageListCache[curl];
    if (hit) {
      var idx = (page && typeof page.index === 'number') ? page.index : -1;
      if (idx >= 0 && idx < hit.pages.length) {
        var img = hit.pages[idx].imageUrl || '';
        if (img) {
          mochen.log('image ok: ' + img.substring(0, 90));
        } else {
          mochen.log('image miss: 缓存无图 ' + curl);
        }
        return Promise.resolve({ imageUrl: img });
      }
    }
    mochen.log('image miss: 页缓存未命中 ' + curl);
    return Promise.resolve({ imageUrl: '' });
  }
};
