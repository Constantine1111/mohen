/**
 * 我爱漫画 (www.woimh.com) — 墨痕 JS 插件
 * 契约来源：keiyoushi/extensions-source zh/woaimanhua (Woaimanhua.kt) + 站点改版后 PC 全链路实测。
 *  - 站点已改版：原 #rankList_2 / p.detail-main-info-title / a.chapteritem 选择器全部失效，
 *    以下选择器为实测新版结构。
 *  - 列表: ul.mh-list div.mh-item（封面为 p.mh-cover 的 background-image）
 *  - 人气: /rank 单页（按 url 去重约 38 本）；最新: /booklist?last=1&page=N（翻页链接判停）
 *  - 搜索: /search?keyword= 单页
 *  - 详情: h1 / .cover img / p.subtitle(作者：) / p.tip span.block(状态：) /
 *    meta[name=description]（「漫画简介：」之后为正文）
 *  - 章节: #detail-list-select a（文档序正序，reverse 后最新在前）；更新时间取自 tip 区
 *  - 阅读页: img src 匹配 /book/{bookId}/{chapterId}/{page}.jpg（http→https），全页一次带回；
 *    新版未暴露付费章节标记，付费章节阅读时将报无图片
 *  - 站点无 CF，curl/netstack 指纹可直连
 * v2（v0.9.3 筛选，对齐 .kt Filters.kt getFilters）：
 *  - fetchFilterList() 静态声明：Header「关键词搜索时不使用筛选」+ 题材（值=标签文本）+
 *    地区（-1/1/2/3/5/7/8）+ 进度（-1/last/0/1；最新=last 时 end=-1 且加 last=1）
 *  - fetchSearchManga 接 filters：空关键词走 /booklist?tag=&area=&end=[&last=1]&page=
 *    （对齐 .kt getBookList 全参构造）；有关键词仍走 /search?keyword= 单页
 */

var BASE = 'https://www.woimh.com';
var UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 ' +
  '(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36';

function parseHtml(html) {
  return new DOMParser().parseFromString(html, 'text/html');
}

function toAbs(href, base) {
  if (!href) {
    return '';
  }
  var h = href.trim();
  if (h.indexOf('https://') === 0 || h.indexOf('http://') === 0) {
    return h;
  }
  if (h.indexOf('//') === 0) {
    return 'https:' + h;
  }
  return base + (h.charAt(0) === '/' ? h : '/' + h);
}

function httpsFix(u) {
  return typeof u === 'string' && u.indexOf('http://') === 0 ? 'https://' + u.substring(7) : (u || '');
}

function elText(el) {
  return el ? (el.textContent || '').replace(/\s+/g, ' ').trim() : '';
}

function firstOf(root, sel) {
  return root ? root.querySelector(sel) : null;
}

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

/** 详情页 HTML 缓存（详情/章节共用，10 分钟） */
var detailCache = {};
/** 阅读页图片缓存（10 分钟） */
var pageListCache = {};

var source = {
  meta: function () {
    return { id: 200005, name: '我爱漫画', lang: 'zh', version: 2 };
  },

  /** v2 筛选器声明（对齐 .kt Filters.kt：Header + TagFilter + AreaFilter + StatusFilter，全静态） */
  fetchFilterList: function () {
    var tags = ['全部', '恋爱', '古风', '校园', '奇幻', '大女主', '治愈', '穿越',
      '励志', '爆笑', '萌系', '玄幻', '日常', '都市', '彩虹', '灵异', '悬疑', '少年'];
    var tagOptions = [];
    for (var i = 0; i < tags.length; i++) {
      tagOptions.push({ label: tags[i], value: tags[i] });
    }
    return Promise.resolve([
      { type: 'header', key: '', title: '关键词搜索时不使用筛选' },
      { type: 'select', key: 'tag', title: '题材', def: '全部', options: tagOptions },
      {
        type: 'select', key: 'area', title: '地区', def: '-1',
        options: [
          { label: '全部', value: '-1' },
          { label: '国产漫画', value: '1' },
          { label: '日本漫画', value: '2' },
          { label: '韩国漫画', value: '3' },
          { label: '欧美漫画', value: '5' },
          { label: '其他漫画', value: '7' },
          { label: '日韩小说', value: '8' }
        ]
      },
      {
        type: 'select', key: 'status', title: '进度', def: '-1',
        options: [
          { label: '全部', value: '-1' },
          { label: '最新', value: 'last' },
          { label: '连载中', value: '0' },
          { label: '已完结', value: '1' }
        ]
      }
    ]);
  },

  reqHeaders: function () {
    return {
      'User-Agent': UA,
      'Referer': BASE + '/',
      'Accept-Language': 'zh-CN,zh;q=0.9'
    };
  },

  /** GET + 瞬时错误退避重试（5xx/网络层，最多 3 次），全请求经节流队列 */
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

  /** 列表项解析：div.mh-item（booklist/search/rank 通用），按 url 去重 */
  parseList: function (doc) {
    var items = doc.querySelectorAll('div.mh-item');
    var seen = {};
    var out = [];
    for (var i = 0; i < items.length; i++) {
      var item = items[i];
      var a = firstOf(item, 'a[href*="/book/mh"]');
      if (!a) {
        continue;
      }
      var href = a.getAttribute('href') || '';
      var url = toAbs(href, BASE);
      if (!url || seen[url]) {
        continue;
      }
      var title = a.getAttribute('title') || elText(firstOf(item, 'h2.title a')) || elText(a);
      if (!title) {
        continue;
      }
      var cover = '';
      var coverEl = firstOf(item, 'p.mh-cover');
      var style = coverEl ? (coverEl.getAttribute('style') || '') : '';
      var m = style.match(/url\(['"]?([^'")]+)/);
      if (m) {
        cover = httpsFix(toAbs(m[1], BASE));
      }
      seen[url] = true;
      out.push({
        url: url,
        title: title,
        thumbnailUrl: cover
      });
    }
    return out;
  },

  /** /booklist 通用列表（v2 对齐 .kt getBookList：tag/area/end(+last) 全参构造） */
  getBookList: function (page, tag, area, status) {
    var self = this;
    var last = status === 'last';
    var url = BASE + '/booklist?tag=' + encodeURIComponent(tag) +
      '&area=' + encodeURIComponent(area) +
      '&end=' + encodeURIComponent(last ? '-1' : status) +
      (last ? '&last=1' : '') +
      '&page=' + page;
    return this.http(url).then(function (r) {
      var doc = parseHtml(r.body);
      var out = self.parseList(doc);
      // 翻页判停：页面存在 page=N+1 之外的更大页码链接则还有下一页
      var hasNext = false;
      var links = doc.querySelectorAll('a[href]');
      for (var i = 0; i < links.length; i++) {
        var m = (links[i].getAttribute('href') || '').match(/page=(\d+)/);
        if (m && parseInt(m[1], 10) > page) {
          hasNext = true;
          break;
        }
      }
      mochen.log('booklist ok(' + tag + '/' + area + '/' + status + ' p' + page +
        '): ' + out.length + ' 条' + (hasNext ? '，有下一页' : '，末页'));
      return { mangas: out, hasNextPage: hasNext };
    });
  },

  fetchPopularManga: function (page) {
    var self = this;
    return this.http(BASE + '/rank').then(function (r) {
      var out = self.parseList(parseHtml(r.body));
      mochen.log('rank ok: ' + out.length + ' 条（单页）');
      return { mangas: out, hasNextPage: false };
    });
  },

  /** 最新 = booklist 的「最新」进度（.kt getLatestMangaList：tag=全部/area=-1/status=last） */
  fetchLatestUpdates: function (page) {
    return this.getBookList(page, '全部', '-1', 'last');
  },

  /** v2 搜索 + 筛选（对齐 .kt getSearchMangaList）：
   *  有关键词 → /search?keyword= 单页（忽略筛选）；
   *  空关键词 → getBookList(page, 题材, 地区, 进度) */
  fetchSearchManga: function (page, query, filters) {
    var self = this;
    var q = String(query || '').trim();
    if (q) {
      return this.http(BASE + '/search?keyword=' + encodeURIComponent(q))
        .then(function (r) {
          var out = self.parseList(parseHtml(r.body));
          mochen.log('search ok: ' + out.length + ' 条（单页）');
          return { mangas: out, hasNextPage: false };
        });
    }
    var f = filters || {};
    return this.getBookList(page, f.tag || '全部', f.area || '-1', f.status || '-1');
  },

  detailHtml: function (url) {
    var hit = detailCache[url];
    if (hit && Date.now() - hit.at < 600000) {
      return Promise.resolve(hit.html);
    }
    return this.http(url).then(function (r) {
      detailCache[url] = { html: r.body, at: Date.now() };
      return r.body;
    });
  },

  fetchMangaDetails: function (manga) {
    return this.detailHtml(manga.url).then(function (html) {
      var doc = parseHtml(html);
      var out = {
        url: manga.url,
        title: elText(firstOf(doc, '.banner_detail_form .info h1')) || manga.title,
        author: '',
        artist: '',
        description: '',
        genre: [],
        status: 0,
        thumbnailUrl: manga.thumbnailUrl || ''
      };
      var coverImg = firstOf(doc, '.banner_detail_form .cover img');
      if (coverImg) {
        var cs = httpsFix(toAbs(coverImg.getAttribute('src') || '', BASE));
        if (cs) {
          out.thumbnailUrl = cs;
        }
      }
      var subs = doc.querySelectorAll('.banner_detail_form .info p.subtitle');
      for (var s = 0; s < subs.length; s++) {
        var t = elText(subs[s]);
        if (t.indexOf('作者：') === 0) {
          out.author = t.substring(3).trim();
        }
      }
      var blocks = doc.querySelectorAll('.banner_detail_form .info p.tip span.block');
      for (var b = 0; b < blocks.length; b++) {
        var bt = elText(blocks[b]);
        if (bt.indexOf('状态：') === 0) {
          if (bt.indexOf('连载') >= 0) {
            out.status = 1;
          } else if (bt.indexOf('完结') >= 0) {
            out.status = 2;
          }
        }
      }
      var tags = doc.querySelectorAll('.banner_detail_form .info p.tip a');
      for (var g = 0; g < tags.length; g++) {
        var tg = elText(tags[g]);
        if (tg) {
          out.genre.push(tg);
        }
      }
      // 简介正文在 meta description 的「漫画简介：」之后
      var metas = doc.querySelectorAll('meta');
      for (var m = 0; m < metas.length; m++) {
        if ((metas[m].getAttribute('name') || '') === 'description') {
          var dc = metas[m].getAttribute('content') || '';
          var idx = dc.indexOf('漫画简介：');
          out.description = idx >= 0 ? dc.substring(idx + 5).trim() : dc.trim();
          break;
        }
      }
      mochen.log('detail ok: ' + out.title + ' / ' + out.author +
        ' / ' + (out.status === 2 ? '完结' : out.status === 1 ? '连载' : '未知'));
      return out;
    });
  },

  fetchChapterList: function (manga) {
    return this.detailHtml(manga.url).then(function (html) {
      var doc = parseHtml(html);
      var out = [];
      var links = doc.querySelectorAll('#detail-list-select a');
      for (var i = 0; i < links.length; i++) {
        var a = links[i];
        var href = a.getAttribute('href') || '';
        var name = elText(a);
        if (!href || !name) {
          continue;
        }
        var num = 0;
        var m = name.match(/第\s*([0-9.]+)\s*[话話回]/);
        if (m) {
          num = parseFloat(m[1]) || 0;
        } else {
          num = i + 1;
        }
        out.push({
          url: toAbs(href, BASE),
          name: name,
          dateUpload: 0,
          chapterNumber: num
        });
      }
      out.reverse();
      // 页面只标注整书更新时间，挂到最新一章
      var dm = html.match(/更新时间：(\d{4}-\d{2}-\d{2})/);
      if (dm && out.length) {
        var ts = Date.parse(dm[1]);
        if (!isNaN(ts)) {
          out[0].dateUpload = ts;
        }
      }
      mochen.log('chapters ok: ' + out.length + ' 章' +
        (out.length ? '，第 1 章: ' + out[0].name : ''));
      return out;
    });
  },

  fetchPageList: function (chapter) {
    var curl = String(chapter.url || '');
    var hit = pageListCache[curl];
    if (hit && Date.now() - hit.at < 600000) {
      return Promise.resolve(hit.pages);
    }
    return this.http(curl).then(function (r) {
      var doc = parseHtml(r.body);
      var out = [];
      var imgs = doc.querySelectorAll('img');
      for (var i = 0; i < imgs.length; i++) {
        var src = imgs[i].getAttribute('src') || '';
        // 正文页图：/book/{bookId}/{chapterId}/{pageHash}.jpg（排除封面/占位图）
        if (/^\/book\/\d+\/\d+\//.test(src.replace(/^https?:\/\/[^/]+/, ''))) {
          out.push({
            index: out.length,
            url: curl,
            imageUrl: httpsFix(src)
          });
        }
      }
      if (out.length === 0) {
        throw new Error('阅读页无图片（可能为付费章节）: ' + curl);
      }
      pageListCache[curl] = { pages: out, at: Date.now() };
      mochen.log('pages ok: ' + out.length + ' 页（图片全量解析）');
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
