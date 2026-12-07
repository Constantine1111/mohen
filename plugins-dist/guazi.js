/**
 * 瓜子漫画 (www.guazimanhua.com) — 墨痕内置 JS 插件（v0.6）
 * 契约来源：keiyoushi/extensions-source zh/guazimanhua (Guazimanhua.kt) + PC 全链路实测：
 *  - 人气/最新/搜索: /category.php?sort=hits|update[&keyword=Q]&page=N
 *  - 列表 article.card；翻页 nav.pager a 文本 '>'
 *  - 详情: comic.php?id=X → .mobile-comic-title / img.mobile-comic-cover /
 *    p.mobile-comic-desc / p.mobile-comic-tags / p.mobile-comic-meta（连载/完结）
 *  - 章节: section.mobile-comic-all-chapters .mobile-chapter-grid a（文档序最新在前，reverse 升序）
 *  - 阅读页: chapter.php?id=X → section[data-reader-images] img src（img.guazicdn.com 绝对地址，全量带回）
 *  - 必须 Windows 桌面 UA（移动 UA 返回 APP 下载页无图）；站点无 CF，netstack 可直连
 * 约定：脚本顶层定义 source 对象；方法集与 CatalogueSource 对齐。
 */

var BASE = 'https://www.guazimanhua.com';
var UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36';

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

/** 详情页 HTML 缓存（详情/章节共用） */
var detailCache = {};
/** 阅读页图片缓存（10 分钟） */
var pageListCache = {};

function cacheGet(url) {
  var entry = detailCache[url];
  if (entry && Date.now() - entry.at < 300000) {
    return entry.html;
  }
  return null;
}

var source = {
  meta: function () {
    return { id: 100103, name: '瓜子漫画', lang: 'zh', version: 1 };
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

  /** category.php 统一列表：params 形如 {sort:'hits', keyword:'x', page:1} */
  fetchCategory: function (params) {
    var qs = 'sort=' + (params.sort || 'hits');
    if (params.keyword) {
      qs += '&keyword=' + encodeURIComponent(params.keyword);
    }
    qs += '&page=' + (params.page || 1);
    return this.http(BASE + '/category.php?' + qs).then(function (r) {
      var doc = parseHtml(r.body);
      var out = [];
      var cards = doc.querySelectorAll('article.card');
      for (var i = 0; i < cards.length; i++) {
        var card = cards[i];
        var titleEl = firstOf(card, 'h3 a');
        var coverEl = firstOf(card, 'a.cover-wrap');
        var img = firstOf(card, 'img.cover');
        if (!titleEl || !coverEl) {
          continue;
        }
        var href = coverEl.getAttribute('href') || titleEl.getAttribute('href') || '';
        var title = elText(titleEl);
        var thumb = img ? (img.getAttribute('src') || img.getAttribute('data-src') || '') : '';
        if (!href || !title) {
          continue;
        }
        out.push({
          url: toAbs(href, BASE),
          title: title,
          thumbnailUrl: toAbs(thumb, BASE)
        });
      }
      var hasNext = false;
      var pagers = doc.querySelectorAll('nav.pager a');
      for (var p = 0; p < pagers.length; p++) {
        if (elText(pagers[p]) === '>') {
          hasNext = true;
          break;
        }
      }
      mochen.log('list ok: ' + out.length + ' 条' + (hasNext ? '，有下一页' : '，末页'));
      return { mangas: out, hasNextPage: hasNext };
    });
  },

  fetchPopularManga: function (page) {
    return this.fetchCategory({ sort: 'hits', page: page });
  },

  fetchLatestUpdates: function (page) {
    return this.fetchCategory({ sort: 'update', page: page });
  },

  fetchSearchManga: function (page, query) {
    return this.fetchCategory({ sort: 'hits', keyword: query, page: page });
  },

  detailHtml: function (url) {
    var hit = cacheGet(url);
    if (hit !== null) {
      return Promise.resolve(hit);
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
        title: elText(firstOf(doc, '.mobile-comic-title')) || manga.title,
        author: '',
        artist: '',
        description: elText(firstOf(doc, 'p.mobile-comic-desc')),
        genre: [],
        status: 0,
        thumbnailUrl: manga.thumbnailUrl || ''
      };
      var tags = elText(firstOf(doc, 'p.mobile-comic-tags'));
      if (tags !== '') {
        var words = tags.split(/[\s,，、]+/);
        for (var i = 0; i < words.length; i++) {
          if (words[i] !== '') {
            out.genre.push(words[i]);
          }
        }
      }
      var strips = doc.querySelectorAll('.cinema-strip > div');
      for (var s = 0; s < strips.length; s++) {
        if (elText(firstOf(strips[s], 'span')) === '作者') {
          out.author = elText(firstOf(strips[s], 'b'));
          break;
        }
      }
      var meta = elText(firstOf(doc, 'p.mobile-comic-meta'));
      if (meta.indexOf('完结') >= 0) {
        out.status = 2;
      } else if (meta.indexOf('连载') >= 0) {
        out.status = 1;
      }
      var cover = firstOf(doc, 'img.mobile-comic-cover');
      if (cover) {
        var cs = cover.getAttribute('src') || cover.getAttribute('data-src') || '';
        if (cs) {
          out.thumbnailUrl = toAbs(cs, BASE);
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
      var links = doc.querySelectorAll('section.mobile-comic-all-chapters div.mobile-chapter-grid a');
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
          num = links.length - i;
        }
        out.push({
          url: toAbs(href, BASE),
          name: name,
          dateUpload: 0,
          chapterNumber: num
        });
      }
      out.reverse();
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
      var sec = doc.querySelector('section[data-reader-images]');
      var imgs = sec ? sec.querySelectorAll('img') : [];
      for (var i = 0; i < imgs.length; i++) {
        var src = imgs[i].getAttribute('src') || imgs[i].getAttribute('data-src') || '';
        if (!src) {
          continue;
        }
        out.push({
          index: out.length,
          url: curl,
          imageUrl: toAbs(src, BASE)
        });
      }
      if (out.length === 0) {
        throw new Error('阅读页无图片: ' + curl);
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
