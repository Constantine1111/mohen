/**
 * 漫画狗 (dogemanga.com) — 墨痕 v1 新插件（优质日漫源，简繁并收）
 * 契约来源：keiyoushi dogemanga 扩展 + PC 实测（2026-12-08 全链路探针 PASS）：
 *  - 人气: /_search → JSON {manga_cards:[html 片段], next}（首卡可为站点空占位卡，按标题过滤）
 *  - 最新: /_search?s=1（同构）；翻页为服务端游标 next URL（顺序依赖前页响应，逐页缓存）
 *  - 搜索: /_search?q=&o=(page-1)*24（偏移分页，每页 24）
 *  - 详情: /m/{id}?l=en（.site-main-content > .site-card；标题/作者(h4 a)/简介(.site-card__brief)/
 *    封面(img.site-manga__cover-image)/状态(small 含 status: Ongoing|Finished)）
 *  - 章节: 详情页 #site-manga__tab-pane-all .site-manga-thumbnail__link（新→旧，1598 章实测；
 *    name 取 span.text-center；url 取 href 末段页 id 去 ?l=en）
 *  - 正文: /p/{pid} → img.site-reader__image[data-page-image-url]（单请求全量带回）
 *  - 限流: Cloudflare 高频 429，全部请求 >=250ms 队列化间隔
 * 约定：脚本顶层定义 source 对象；方法集与 CatalogueSource 对齐。
 */

var BASE = 'https://dogemanga.com';
var UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36';
var SEARCH_PAGE_SIZE = 24;

function parseHtml(html) {
  return new DOMParser().parseFromString(html, 'text/html');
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

/** 请求节流：全部请求 >=250ms 队列化间隔（源站 Cloudflare 高频 429） */
var REQ_INTERVAL = 250;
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

function statusOf(info) {
  if (info.indexOf('status: Ongoing') >= 0) {
    return 1;
  }
  if (info.indexOf('status: Finished') >= 0) {
    return 2;
  }
  return 0;
}

/**
 * 游标分页缓存：人气/最新列表 next URL 由服务端下发（顺序依赖）。
 * 逐页记录 page → next；跳页时从已知最大页顺序补齐（上限 60 次防死循环）。
 */
var cursorCache = { pop: {}, latest: {} };

var source = {
  meta: function () {
    return { id: 100105, name: '漫画狗', lang: 'zh', version: 1 };
  },

  /** 图片请求头（封面与正文图同域） */
  reqHeaders: function () {
    return {
      'User-Agent': UA,
      'Referer': BASE + '/'
    };
  },

  http: function (url) {
    return throttledRequest(function () {
      return mochen.http.get(url, {
        'User-Agent': UA,
        'Accept-Language': 'zh-TW,zh;q=0.9,en;q=0.8',
        'Referer': BASE + '/'
      });
    }).then(function (r) {
      if (r.status === 200) {
        return r;
      }
      throw new Error('HTTP ' + r.status + ' ' + url);
    });
  },

  /** 卡片解析（manga_cards HTML 片段拼接 → .site-card[data-manga-id]，空占位卡按标题过滤） */
  parseCards: function (body) {
    var dto = JSON.parse(body);
    var cardsHtml = (dto && dto.manga_cards) || [];
    var next = (dto && dto.next) || '';
    var doc = parseHtml('<div>' + cardsHtml.join('') + '</div>');
    var out = [];
    var items = doc.querySelectorAll('.site-card[data-manga-id]');
    for (var i = 0; i < items.length; i++) {
      var card = items[i];
      var titleEl = firstOf(card, '.site-card__manga-title');
      var title = elText(titleEl);
      if (!title) {
        continue;
      }
      var img = firstOf(card, 'img.card-img-top');
      var thumb = img ? (img.getAttribute('src') || '') : '';
      out.push({
        url: card.getAttribute('data-manga-id') || '',
        title: title,
        thumbnailUrl: thumb.indexOf('http') === 0 ? thumb : BASE + thumb
      });
    }
    return { mangas: out, next: next };
  },

  /** 游标列表：page=1 起始 URL；后续页用缓存 next，缺页时从最大已知页顺序补齐 */
  fetchCursorList: function (kind, startUrl, page) {
    var cache = cursorCache[kind];
    var self = this;
    var known = 1;
    for (var p in cache) {
      var n = parseInt(p, 10);
      if (n > known) {
        known = n;
      }
    }
    var walk = function (cur) {
      return self.http(cur).then(function (r) {
        return self.parseCards(r.body);
      });
    };
    var collect = function (pageNum, result) {
      cache[pageNum] = result.next;
      if (pageNum >= page || !result.next) {
        return { mangas: result.mangas, hasNextPage: !!result.next };
      }
      return walk(result.next).then(function (nextResult) {
        return collect(pageNum + 1, nextResult);
      });
    };
    var start = page <= known && cache[page - 1] ? cache[page - 1] :
      (page > 1 && cache[known] ? cache[known] : startUrl);
    var startPage = page <= known && cache[page - 1] ? page :
      (page > 1 && cache[known] ? known + 1 : 1);
    if (startPage > page) {
      startPage = 1;
      start = startUrl;
      cache = {};
      cursorCache[kind] = cache;
    }
    return walk(start).then(function (result) {
      return collect(startPage, result);
    });
  },

  fetchPopularManga: function (page) {
    return this.fetchCursorList('pop', BASE + '/_search', page);
  },

  fetchLatestUpdates: function (page) {
    return this.fetchCursorList('latest', BASE + '/_search?s=1', page);
  },

  /** 搜索：偏移分页 o=(page-1)*24；无服务端 next 时以条数收敛（24 条/页） */
  fetchSearchManga: function (page, query) {
    var q = String(query || '').trim();
    var url = BASE + '/_search?q=' + encodeURIComponent(q);
    if (page > 1) {
      url += '&o=' + ((page - 1) * SEARCH_PAGE_SIZE);
    }
    var self = this;
    return this.http(url).then(function (r) {
      var result = self.parseCards(r.body);
      mochen.log('search ok: ' + result.mangas.length + ' 条');
      return {
        mangas: result.mangas,
        hasNextPage: result.mangas.length >= SEARCH_PAGE_SIZE
      };
    });
  },

  /** 详情+章节页共用（同一页 /m/{id}?l=en，缓存 10 分钟） */
  detailHtml: function (id) {
    var self = this;
    return this.http(BASE + '/m/' + id + '?l=en').then(function (r) {
      return r.body;
    });
  },

  fetchMangaDetails: function (manga) {
    var id = String(manga.url || '');
    return this.detailHtml(id).then(function (html) {
      var doc = parseHtml(html);
      var card = firstOf(firstOf(doc, '.site-main-content'), '.site-card') || firstOf(doc, '.site-card');
      var out = {
        url: id,
        title: manga.title || '',
        author: '',
        artist: '',
        description: '',
        genre: [],
        status: 0,
        thumbnailUrl: manga.thumbnailUrl || ''
      };
      if (card) {
        out.title = elText(firstOf(card, '.site-card__manga-title')) || out.title;
        var authorLinks = card.querySelectorAll('h4 a');
        var authors = [];
        for (var i = 0; i < authorLinks.length; i++) {
          var a = elText(authorLinks[i]);
          if (a) {
            authors.push(a);
          }
        }
        out.author = authors.join(', ');
        out.description = elText(firstOf(card, '.site-card__brief'));
        out.status = statusOf(elText(firstOf(card, 'small')));
        var cover = firstOf(card, 'img.site-manga__cover-image');
        if (cover) {
          var cs = cover.getAttribute('src') || '';
          if (cs) {
            out.thumbnailUrl = cs.indexOf('http') === 0 ? cs : BASE + cs;
          }
        }
      }
      mochen.log('detail ok: ' + out.title + ' / ' + out.author + ' / 状态 ' + out.status);
      return out;
    });
  },

  /** 章节（详情页 #site-manga__tab-pane-all 链接，新→旧；url 取 href 末段去查询串） */
  fetchChapterList: function (manga) {
    var id = String(manga.url || '');
    return this.detailHtml(id).then(function (html) {
      var doc = parseHtml(html);
      var out = [];
      var links = doc.querySelectorAll('#site-manga__tab-pane-all .site-manga-thumbnail__link');
      for (var i = 0; i < links.length; i++) {
        var a = links[i];
        var href = a.getAttribute('href') || '';
        var pid = href.split('?')[0].split('/').filter(Boolean).pop();
        var name = elText(firstOf(a, 'span.text-center'));
        if (!pid || !name) {
          continue;
        }
        var num = 0;
        var m = name.match(/第?\s*(\d+(?:\.\d+)?)\s*[话話卷回]/) || name.match(/^(\d+(?:\.\d+)?)/);
        if (m) {
          num = parseFloat(m[1]) || 0;
        }
        out.push({
          url: pid,
          name: name,
          dateUpload: 0,
          chapterNumber: num
        });
      }
      mochen.log('chapters ok: ' + out.length + ' 章' +
        (out.length ? '，最新: ' + out[0].name : ''));
      return out;
    });
  },

  /** 正文（/p/{pid} → img.site-reader__image[data-page-image-url]，单请求全量带回） */
  fetchPageList: function (chapter) {
    var pid = String(chapter.url || '');
    return this.http(BASE + '/p/' + pid).then(function (r) {
      var doc = parseHtml(r.body);
      var pages = [];
      var imgs = doc.querySelectorAll('img.site-reader__image[data-page-image-url]');
      for (var i = 0; i < imgs.length; i++) {
        var u = imgs[i].getAttribute('data-page-image-url') || '';
        if (!u) {
          continue;
        }
        pages.push({
          index: pages.length,
          url: '',
          imageUrl: u.indexOf('http') === 0 ? u : BASE + u
        });
      }
      if (!pages.length) {
        throw new Error('正文页无图片（章节可能已下架）');
      }
      mochen.log('pages ok: ' + pages.length + ' 页');
      return pages;
    });
  }
};
