/**
 * 漫画1234 (m.wmh1234.com) — 墨痕内置 JS 插件（v0.6）
 * 契约来源：keiyoushi/extensions-source zh/mh1234 (MH1234.kt) + PC 全链路实测：
 *  - 人气/最新: /category/order/hits|addtime[/page/N]
 *  - 搜索: /search/{q}[/page/N]；列表 article.comic-card
 *  - 详情+章节同页: #mintWorkTitle / .mint-work-info p / #mintIntroPanel
 *    / .mint-chapter-grid a（文档序最新在前，需 reverse 升序）
 *  - 阅读链: 章节页 302 到 /go/{token}，页面内 replace("https://reader.hqread.cc/r/{token}")
 *    跳阅读器域，img.reader-image 的 data-src 为带签名 CDN 图（全页一次带回）
 *  - 站点无 CF，curl/netstack 指纹可直连（区别于 90mh/copymanga）
 * v2（v0.9.3 筛选，对齐 .kt MH1234.kt supportsFilterFetching）：
 *  - fetchFilterList()：题材动态抓取（GET /category/ 解析首个 .filter-group 的
 *    a.filter-tag（101 项，tags 段 id；.kt 取尾段已失效），失败降级为 状态+排序；
 *    label=文本/value=href 末段 id，含「全部」0，共 107 项，会话缓存；
 *    失败降级为仅 状态+排序，零影响）+ 状态（全部0/连载1/完结2）+
 *    排序（最新id/热门hits/更新addtime）
 *  - fetchSearchManga 接 filters：空关键词 → /category/tags/{题材}/finish/{状态}/order/{排序}
 *    [/page/N]（实测有效）；有关键词 → /search/{q}[/page/N]（筛选无效）
 * 约定：脚本顶层定义 source 对象；方法集与 CatalogueSource 对齐。
 */

var BASE = 'https://m.wmh1234.com';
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
/** 阅读页结构+图片缓存（10 分钟；签名 URL 有时效） */
var pageListCache = {};

/** v2 动态题材缓存（/category/ a.filter-tag，会话级） */
var genreCache = null;

function cacheGet(url) {
  var entry = detailCache[url];
  if (entry && Date.now() - entry.at < 300000) {
    return entry.html;
  }
  return null;
}

var source = {
  meta: function () {
    return { id: 100102, name: '漫画1234', lang: 'zh', version: 3 };
  },

  /** v2 筛选器声明（对齐 .kt：题材动态 + 状态 + 排序；题材抓取失败降级为仅 状态+排序） */
  fetchFilterList: function () {
    var buildDefs = function (genres) {
      var defs = [];
      if (genres && genres.length) {
        defs.push({ type: 'select', key: 'genre', title: '题材', def: genres[0].value, options: genres });
      }
      defs.push({
        type: 'select', key: 'status', title: '状态', def: '0',
        options: [
          { label: '全部', value: '0' },
          { label: '连载', value: '1' },
          { label: '完结', value: '2' }
        ]
      });
      defs.push({
        type: 'select', key: 'sort', title: '排序', def: 'id',
        options: [
          { label: '最新', value: 'id' },
          { label: '热门', value: 'hits' },
          { label: '更新', value: 'addtime' }
        ]
      });
      return defs;
    };
    if (genreCache) {
      return Promise.resolve(buildDefs(genreCache));
    }
    return this.http(BASE + '/category/').then(function (r) {
      var doc = parseHtml(r.body);
      // 题材组 = 首个 .filter-group（状态/排序组的 a.filter-tag 同类名但值在
      // finish/order 段，混入会污染题材表；.kt substringAfterLast("/") 在当前站点
      // 已失效——105 个锚点都取到排序值 hits，此处取 tags 段的 id 修正）
      var group = firstOf(doc, '.filter-group');
      var tags = group ? group.querySelectorAll('a.filter-tag') : doc.querySelectorAll('a.filter-tag');
      var genres = [];
      var seen = {};
      for (var i = 0; i < tags.length; i++) {
        var label = elText(tags[i]);
        var href = tags[i].getAttribute('href') || '';
        // href 形如 /category/tags/{id}/finish/{status}/order/{sort}，取 tags 段的 id
        var m = href.match(/\/tags\/([^/?#]+)/);
        var id = m ? m[1] : '';
        if (!label || !id || seen[id]) {
          continue;
        }
        seen[id] = true;
        genres.push({ label: label, value: id });
      }
      genreCache = genres;
      mochen.log('genres ok: ' + genres.length + ' 项');
      return buildDefs(genres);
    }).catch(function (e) {
      mochen.log('题材抓取失败，降级为 状态+排序: ' + String((e && e.message) || e));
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

  fetchList: function (path) {
    return this.http(BASE + path).then(function (r) {
      var doc = parseHtml(r.body);
      var out = [];
      var cards = doc.querySelectorAll('article.comic-card');
      for (var i = 0; i < cards.length; i++) {
        var card = cards[i];
        var a = firstOf(card, 'a.comic-card__link');
        if (!a) {
          continue;
        }
        var href = a.getAttribute('href') || '';
        var title = elText(firstOf(a, '.comic-card__title')) ||
          elText(firstOf(card, '.comic-card__title'));
        var img = firstOf(a, 'img.comic-card__image') || firstOf(card, 'img.comic-card__image');
        var thumb = img ? (img.getAttribute('data-src') || img.getAttribute('src') || '') : '';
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
      var pagers = doc.querySelectorAll('.pagination-wrapper a');
      for (var p = 0; p < pagers.length; p++) {
        var t = elText(pagers[p]);
        if (t === '下一页' || t === '>') {
          hasNext = true;
          break;
        }
      }
      mochen.log('list ok: ' + out.length + ' 条' + (hasNext ? '，有下一页' : '，末页'));
      return { mangas: out, hasNextPage: hasNext };
    });
  },

  fetchPopularManga: function (page) {
    return this.fetchList('/category/order/hits' + (page > 1 ? '/page/' + page : ''));
  },

  fetchLatestUpdates: function (page) {
    return this.fetchList('/category/order/addtime' + (page > 1 ? '/page/' + page : ''));
  },

  /** v2 搜索 + 筛选（对齐 .kt getSearchMangaList）：
   *  有关键词 → /search/{q}[/page/N]（筛选无效）；
   *  空关键词 → /category/tags/{题材}/finish/{状态}/order/{排序}[/page/N] */
  fetchSearchManga: function (page, query, filters) {
    var q = String(query || '').trim();
    if (q) {
      return this.fetchList('/search/' + encodeURIComponent(q) + (page > 1 ? '/page/' + page : ''));
    }
    var f = filters || {};
    var genre = f.genre || '0';
    var status = f.status || '0';
    var sort = f.sort || 'id';
    return this.fetchList('/category/tags/' + encodeURIComponent(genre) +
      '/finish/' + encodeURIComponent(status) +
      '/order/' + encodeURIComponent(sort) +
      (page > 1 ? '/page/' + page : ''));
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
        title: elText(firstOf(doc, '#mintWorkTitle')) || manga.title,
        author: '',
        artist: '',
        description: '',
        genre: [],
        status: 0,
        thumbnailUrl: manga.thumbnailUrl || ''
      };
      var infos = doc.querySelectorAll('.mint-work-info p');
      for (var i = 0; i < infos.length; i++) {
        var t = elText(infos[i]);
        if (i === 0 && t !== '') {
          out.author = t.replace(/\s*著$/, '');
        } else if (i === 1) {
          var statusTag = elText(firstOf(infos[i], '.mint-tag'));
          if (statusTag === '连载') {
            out.status = 1;
          } else if (statusTag === '完结') {
            out.status = 2;
          }
          var own = infos[i].textContent || '';
          var parts = own.replace(/\s+/g, ' ').split(' ');
          for (var g = 0; g < parts.length; g++) {
            var word = parts[g].trim();
            if (word !== '' && word !== '连载' && word !== '完结') {
              out.genre.push(word);
            }
          }
        }
      }
      out.description = elText(firstOf(doc, '#mintIntroPanel > div'));
      // v3: 站点详情页改版，封面节点由 img.comic-cover 改为 img.mint-work-cover（id=mintWorkCover）；
      // 旧选择器保留作降级，防旧版页面回滚
      var cover = firstOf(doc, 'img.mint-work-cover') || firstOf(doc, '#mintWorkCover') ||
        firstOf(doc, 'img.comic-cover') || firstOf(doc, '.comic-cover img');
      if (cover) {
        var cs = cover.getAttribute('data-src') || cover.getAttribute('src') || '';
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
      var links = doc.querySelectorAll('.mint-chapter-grid a');
      for (var i = 0; i < links.length; i++) {
        var a = links[i];
        var href = a.getAttribute('href') || '';
        var name = elText(a);
        if (!href || !name || name.indexOf('APP') >= 0) {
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
    var self = this;
    return this.http(curl).then(function (r) {
      var body = r.body;
      // 章节页含 replace("https://reader.hqread.cc/r/xxx") 跳阅读器域
      var m = body.match(/replace\(["'](https?:\/\/[^"']+)["']/);
      var finalUrl = curl;
      if (m) {
        finalUrl = m[1];
        var rr = self.http(finalUrl);
        return rr.then(function (r2) {
          return { body: r2.body, url: finalUrl };
        });
      }
      return { body: body, url: finalUrl };
    }).then(function (res) {
      var doc = parseHtml(res.body);
      var out = [];
      var imgs = doc.querySelectorAll('img.reader-image');
      for (var i = 0; i < imgs.length; i++) {
        var src = imgs[i].getAttribute('data-src') || imgs[i].getAttribute('src') || '';
        out.push({
          index: i,
          url: res.url,
          imageUrl: toAbs(src, res.url)
        });
      }
      if (out.length === 0) {
        throw new Error('阅读页无图片: ' + res.url);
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
