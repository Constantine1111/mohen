/**
 * 九零漫画 (www.90mh.cc) — 墨痕 v0.4 首个内置 JS 插件
 * 契约来源：keiyoushi jiuling 扩展反编译 (u0/Generated) + PC 实测：
 *  - 人气/最新: /list/click/?page=N、/list/update/?page=N (www, ul#contList > li)
 *  - 搜索: /search/?keywords=Q&page=N (www)
 *  - 详情+章节列表: /manhua/{slug}/ (www desktop 版, ul[id^=chapter-list-])
 *  - 阅读页: m.90mh.cc /manhua/{slug}/{cid}.html -> #k_total 总页数,
 *    #chapter-image img 首图; 第 n 页 URL 为 {cid}-{n}.html
 *    （fetchPageList 只带回结构秒回；fetchPageImage 逐页懒解析图片地址）
 *  - 防护: 挑战时返回 403 + JS 跳转体并下发 Set-Cookie，原生 cookie jar
 *    采集后重试即可通过（本文件 http() 的 403/429 退避重试）
 * v2（v0.9.3 筛选，对齐 SinMH.kt supportsFilterFetching + Filters.kt）：
 *  - fetchFilterList()：分类动态抓取（GET /list/ 解析 .filter-nav 子项：
 *    div.filter-item > label + a（label=组名，a=选项，uriPart=href 去 /list/ 前后缀，
 *    「全部」→ 空串；实测 4 组，会话缓存，失败降级为仅排序）+
 *    Header「分类筛选（搜索文本时无效）」+ 排序方式（post//-post//update//-update//click//-click/）
 *  - fetchSearchManga 接 filters：空关键词 → /list/{cat1}-{cat2}-…-{sort}/?page=N
 *    （.kt joinTo 构造，空分类段为 /list/-/{sort}/；实测两种格式均 200）；
 *    有关键词 → /search/?keywords=&page=（分类无效）
 * 约定：脚本顶层定义 source 对象；方法集与 CatalogueSource 对齐。
 */

var BASE = 'https://www.90mh.cc';
var MBASE = 'https://m.90mh.cc';
var UA = 'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36';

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

/**
 * 请求节流：所有请求保持 >=400ms 间隔（队列化），防 90mh 高频 403/429 限流。
 * 真机实测 4 并发逐页解析图片地址会触发源站限流，节流后页面加载平稳。
 */
var REQ_INTERVAL = 400;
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

/** 阅读页图片：兼容 img / mip-img（MIP 站点） */
function chapterImageOf(doc) {
  var el = firstOf(doc, '#chapter-image img') || firstOf(doc, '#chapter-image mip-img');
  if (!el) {
    return '';
  }
  var src = el.getAttribute('src') || el.getAttribute('data-src') || '';
  return src ? toAbs(src, MBASE) : '';
}

/** 详情页 HTML 缓存（fetchMangaDetails 与 fetchChapterList 共用一次抓取） */
var detailCache = {};

/** v2 动态分类缓存（/list/ .filter-nav，会话级：[{name, options:[{label,value}]}]） */
var categoryCache = null;

/** 章节页结构缓存（fetchPageList 结果，10 分钟） */
var pageListCache = {};

/** 单页图片地址缓存（fetchPageImage 结果，10 分钟） */
var pageImageCache = {};

function cacheGet(url) {
  var entry = detailCache[url];
  if (entry && Date.now() - entry.at < 300000) {
    return entry.html;
  }
  return null;
}

var source = {
  meta: function () {
    return { id: 100101, name: '九零漫画', lang: 'zh', version: 2 };
  },

  /** v2 筛选器声明（对齐 SinMH.kt getFilterList：动态分类组 + SortFilter；抓取失败降级为仅排序） */
  fetchFilterList: function () {
    var buildDefs = function (cats) {
      var defs = [];
      if (cats && cats.length) {
        defs.push({ type: 'header', key: '', title: '分类筛选（搜索文本时无效）' });
        for (var i = 0; i < cats.length; i++) {
          defs.push({
            type: 'select', key: 'cat' + i, title: cats[i].name,
            def: cats[i].options.length ? cats[i].options[0].value : '',
            options: cats[i].options
          });
        }
      }
      defs.push({
        type: 'select', key: 'sort', title: '排序方式', def: 'post/',
        options: [
          { label: '按发布排序', value: 'post/' },
          { label: '按发布排序(逆序)', value: '-post/' },
          { label: '按更新排序', value: 'update/' },
          { label: '按更新排序(逆序)', value: '-update/' },
          { label: '按点击排序', value: 'click/' },
          { label: '按点击排序(逆序)', value: '-click/' }
        ]
      });
      return defs;
    };
    if (categoryCache) {
      return Promise.resolve(buildDefs(categoryCache));
    }
    return this.http(BASE + '/list/').then(function (r) {
      var doc = parseHtml(r.body);
      var nav = firstOf(doc, '.filter-nav');
      var cats = [];
      if (nav) {
        var groups = nav.children;
        for (var i = 0; i < groups.length; i++) {
          var g = groups[i];
          var label = firstOf(g, 'label');
          var name = label ? elText(label) : '';
          if (!name) {
            continue;
          }
          var tags = g.querySelectorAll('a');
          var options = [];
          var seen = {};
          for (var t = 0; t < tags.length; t++) {
            var text = elText(tags[t]);
            var href = tags[t].getAttribute('href') || '';
            var part = href.replace(/^\/list\//, '').replace(/\/+$/, '');
            if (!text || seen[text + '=' + part]) {
              continue;
            }
            seen[text + '=' + part] = true;
            options.push({ label: text, value: part });
          }
          if (options.length) {
            cats.push({ name: name, options: options });
          }
        }
      }
      categoryCache = cats;
      mochen.log('分类抓取 ok: ' + cats.length + ' 组');
      return buildDefs(cats);
    }).catch(function (e) {
      mochen.log('分类抓取失败，降级为仅排序: ' + String((e && e.message) || e));
      return buildDefs(null);
    });
  },

  reqHeaders: function () {
    return {
      'User-Agent': UA,
      'Referer': BASE + '/',
      'Accept-Language': 'zh-CN,zh;q=0.9'
    };
  },

  /** 带挑战重试的 GET：403/429/405（挑战）/ 502/504（源站瞬时错误）/ 网络层异常均退避重试（最多 3 次）；全部请求经节流队列 */
  http: function (url) {
    var self = this;
    var attempt = 0;
    function once() {
      return throttledRequest(function () {
        return mochen.http.get(url, self.reqHeaders());
      }).then(function (r) {
        if (r.status === 200) {
          return r;
        }
        if ((r.status === 403 || r.status === 429 || r.status === 405 ||
             r.status === 502 || r.status === 504) && attempt < 3) {
          attempt += 1;
          mochen.log('challenge ' + r.status + ' retry #' + attempt + ' ' + url);
          return sleep(attempt * 1200).then(once);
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

  fetchList: function (path) {
    var self = this;
    return this.http(BASE + path).then(function (r) {
      var doc = parseHtml(r.body);
      var out = [];
      var items = doc.querySelectorAll('#contList > li');
      for (var i = 0; i < items.length; i++) {
        var li = items[i];
        var a = li.querySelector('p > a, h3 > a') || li.querySelector('a.cover');
        if (!a) {
          continue;
        }
        var href = a.getAttribute('href') || '';
        var img = li.querySelector('img');
        var thumb = img ? (img.getAttribute('data-src') || img.getAttribute('src') || '') : '';
        var title = elText(a) || (img ? (img.getAttribute('alt') || '') : '');
        if (!href || !title) {
          continue;
        }
        out.push({
          url: toAbs(href, BASE),
          title: title,
          thumbnailUrl: toAbs(thumb, BASE)
        });
      }
      var next = doc.querySelector('ul.pagination > li.next:not(.disabled)');
      mochen.log('list ok: ' + out.length + ' 条' + (next ? '，有下一页' : '，末页'));
      return { mangas: out, hasNextPage: !!next };
    });
  },

  fetchPopularManga: function (page) {
    return this.fetchList('/list/click/?page=' + page);
  },

  fetchLatestUpdates: function (page) {
    return this.fetchList('/list/update/?page=' + page);
  },

  /** v2 搜索 + 筛选（对齐 SinMH.kt getSearchMangaList）：
   *  有关键词 → /search/?keywords=&page=（分类无效）；
   *  空关键词 → /list/{cat1}-{cat2}-…-{sort}/?page=N（.kt joinTo 构造，空分类为 /list/-/{sort}/） */
  fetchSearchManga: function (page, query, filters) {
    var q = String(query || '').trim();
    if (q) {
      return this.fetchList('/search/?keywords=' + encodeURIComponent(q) + '&page=' + page);
    }
    var f = filters || {};
    var parts = [];
    if (categoryCache) {
      for (var i = 0; i < categoryCache.length; i++) {
        var v = f['cat' + i];
        if (v) {
          parts.push(String(v));
        }
      }
    }
    var sort = f.sort || 'post/';
    return this.fetchList('/list/' + parts.join('-') + '-/' + sort + '?page=' + page);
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
        title: elText(firstOf(doc, '.book-title h1 span')) || manga.title,
        author: '',
        artist: '',
        description: '',
        genre: [],
        status: 0,
        thumbnailUrl: manga.thumbnailUrl || ''
      };
      var lis = doc.querySelectorAll('ul.detail-list > li');
      for (var i = 0; i < lis.length; i++) {
        var li = lis[i];
        var t = elText(li);
        if (t.indexOf('漫画作者') >= 0) {
          out.author = elText(firstOf(li, 'a'));
        } else if (t.indexOf('漫画剧情') >= 0) {
          var tags = li.querySelectorAll('a');
          for (var j = 0; j < tags.length; j++) {
            var g = elText(tags[j]).replace(/^#/, '');
            if (g) {
              out.genre.push(g);
            }
          }
        } else if (t.indexOf('漫画状态') >= 0) {
          var s = elText(firstOf(li, 'a'));
          if (s === '已完结') {
            out.status = 2;
          } else if (s === '连载中') {
            out.status = 1;
          }
        }
      }
      var intro = firstOf(doc, '#intro-all p') || firstOf(doc, '#intro-cut p');
      out.description = elText(intro);
      var cover = firstOf(doc, 'img.pic') || firstOf(doc, '.book-cover img');
      if (cover) {
        var cs = cover.getAttribute('src') || cover.getAttribute('data-src') || '';
        if (cs) {
          out.thumbnailUrl = toAbs(cs, BASE);
        }
      }
      mochen.log('detail ok: ' + out.title + ' / ' + out.author +
        ' / ' + (out.status === 2 ? '已完结' : out.status === 1 ? '连载中' : '未知'));
      return out;
    });
  },

  fetchChapterList: function (manga) {
    return this.detailHtml(manga.url).then(function (html) {
      var doc = parseHtml(html);
      var out = [];
      var uls = doc.querySelectorAll('ul[id^="chapter-list-"]');
      for (var u = 0; u < uls.length; u++) {
        var links = uls[u].querySelectorAll('li a');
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
          }
          out.push({
            url: toAbs(href, BASE),
            name: name,
            dateUpload: 0,
            chapterNumber: num
          });
        }
      }
      mochen.log('chapters ok: ' + out.length + ' 章' +
        (out.length ? '，第 1 章: ' + out[0].name : ''));
      return out;
    });
  },

  fetchPageList: function (chapter) {
    var murl = String(chapter.url || '').replace('www.90mh.cc', 'm.90mh.cc');
    var hit = pageListCache[murl];
    if (hit && Date.now() - hit.at < 600000) {
      return Promise.resolve(hit.pages);
    }
    return this.http(murl).then(function (r) {
      var doc = parseHtml(r.body);
      var totalEl = firstOf(doc, '#k_total');
      var total = totalEl ? (parseInt(elText(totalEl), 10) || 1) : 1;
      var pages = [{ index: 0, url: murl, imageUrl: chapterImageOf(doc) }];
      var base = murl.replace(/\.html$/, '');
      for (var n = 2; n <= total; n++) {
        pages.push({ index: n - 1, url: base + '-' + n + '.html', imageUrl: '' });
      }
      pageListCache[murl] = { pages: pages, at: Date.now() };
      mochen.log('pages ok: ' + total + ' 页（首页图片已预解析）');
      return pages;
    });
  },

  /** 懒解析单页图片地址（阅读器逐页调用；失败 imageUrl 为空串由 UI 占位） */
  fetchPageImage: function (chapter, page) {
    var purl = String((page && page.url) || '');
    if (!purl) {
      return Promise.resolve({ imageUrl: '' });
    }
    var hit = pageImageCache[purl];
    if (hit && Date.now() - hit.at < 600000) {
      return Promise.resolve({ imageUrl: hit.imageUrl });
    }
    return this.http(purl).then(function (r) {
      var img = chapterImageOf(parseHtml(r.body));
      if (img) {
        pageImageCache[purl] = { imageUrl: img, at: Date.now() };
        mochen.log('image ok: ' + img.substring(0, 90));
      } else {
        mochen.log('image miss: 页面无图片节点 ' + purl);
      }
      return { imageUrl: img };
    }).catch(function (e) {
      mochen.log('fetchPageImage failed ' + purl + ': ' +
        String((e && e.message) || e));
      return { imageUrl: '' };
    });
  }
};
