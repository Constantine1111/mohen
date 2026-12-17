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
 * v2（v0.9.3 筛选，对齐 .kt Filters.kt buildFilterList）：
 *  - fetchFilterList() 静态声明：Header「筛选条件（应用后需重新搜索）」+
 *    分类 cid24 项（全部0/耽美41/…/其它27）+ 地区 city（0/42/43/77/78/338）+
 *    受众 audience（0/1/2）+ 进度 is_end（0/连载中2/已完结1）+
 *    排序（今日热门daily/人气hits/更新update/评分score，默认人气）
 *  - fetchSearchManga 接 filters：keyword 与筛选共存（.kt 行为），
 *    全部项(0)不传参，/category.php?…&sort=&page=
 * v3（v0.12.2 改版加固）：站点在「mobile-comic-*」与「#chapters/all-chapter-grid」
 *  两套 DOM 之间切换过，曾导致章节/图片抓取失败；本版改为多候选选择器 fallback，
 *  新旧结构都能解析；章节号兼容「334 标题」格式；图片优先精确正文图避免混入封面。
 *  注意：本源 id 固定 100103，与造源工坊测试源（100203）区分。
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
    return { id: 100103, name: '瓜子漫画', lang: 'zh', version: 3 };
  },

  /** v2 筛选器声明（对齐 .kt Filters.kt 五筛选器 + Header，全静态） */
  fetchFilterList: function () {
    return Promise.resolve([
      { type: 'header', key: '', title: '筛选条件（应用后需重新搜索）' },
      {
        type: 'select', key: 'genre', title: '分类', def: '0',
        options: [
          { label: '全部', value: '0' },
          { label: '耽美', value: '41' },
          { label: '恋爱', value: '9' },
          { label: '校园', value: '29' },
          { label: '霸总', value: '5' },
          { label: '都市', value: '42' },
          { label: '穿越', value: '8' },
          { label: '古风', value: '23' },
          { label: '玄幻', value: '25' },
          { label: '奇幻', value: '31' },
          { label: '科幻', value: '22' },
          { label: '灵异', value: '21' },
          { label: '动作', value: '54' },
          { label: '悬疑', value: '11' },
          { label: '冒险', value: '30' },
          { label: '搞笑', value: '15' },
          { label: '热血', value: '13' },
          { label: '恐怖', value: '14' },
          { label: '系统', value: '148' },
          { label: '逆袭', value: '97' },
          { label: '脑洞', value: '55' },
          { label: '复仇', value: '61' },
          { label: '真人', value: '17' },
          { label: '其它', value: '27' }
        ]
      },
      {
        type: 'select', key: 'region', title: '地区', def: '0',
        options: [
          { label: '全部', value: '0' },
          { label: '大陆', value: '42' },
          { label: '欧美', value: '43' },
          { label: '港台', value: '77' },
          { label: '日韩', value: '78' },
          { label: '国漫', value: '338' }
        ]
      },
      {
        type: 'select', key: 'audience', title: '受众', def: '0',
        options: [
          { label: '全部', value: '0' },
          { label: '男频', value: '1' },
          { label: '女频', value: '2' }
        ]
      },
      {
        type: 'select', key: 'status', title: '进度', def: '0',
        options: [
          { label: '全部', value: '0' },
          { label: '连载中', value: '2' },
          { label: '已完结', value: '1' }
        ]
      },
      {
        type: 'select', key: 'sort', title: '排序', def: 'hits',
        options: [
          { label: '今日热门', value: 'daily' },
          { label: '人气', value: 'hits' },
          { label: '更新', value: 'update' },
          { label: '评分', value: 'score' }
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

  /** category.php 统一列表（v2：筛选参数非「全部」时拼接；params 形如
   *  {sort, keyword, page, cid, city, audience, isEnd}） */
  fetchCategory: function (params) {
    var qs = 'sort=' + (params.sort || 'hits');
    if (params.keyword) {
      qs += '&keyword=' + encodeURIComponent(params.keyword);
    }
    if (params.cid && params.cid !== '0') {
      qs += '&cid=' + encodeURIComponent(params.cid);
    }
    if (params.city && params.city !== '0') {
      qs += '&city=' + encodeURIComponent(params.city);
    }
    if (params.audience && params.audience !== '0') {
      qs += '&audience=' + encodeURIComponent(params.audience);
    }
    if (params.isEnd && params.isEnd !== '0') {
      qs += '&is_end=' + encodeURIComponent(params.isEnd);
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

  /** v2 搜索 + 筛选（对齐 .kt getSearchMangaList：关键词与筛选共存，全部项不传参） */
  fetchSearchManga: function (page, query, filters) {
    var f = filters || {};
    return this.fetchCategory({
      sort: f.sort || 'hits',
      keyword: String(query || '').trim(),
      page: page,
      cid: f.genre || '0',
      city: f.region || '0',
      audience: f.audience || '0',
      isEnd: f.status || '0'
    });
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
        // v3: 站点用 " / " 作分隔符，补 / 与 · 避免把斜杠当成独立标签
        var words = tags.split(/[\s,，、/·]+/);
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
      // v3: 站点在两套 DOM 间切换过，逐个候选取命中最多的一组，避免改版期抓空
      var candidates = [
        'section.mobile-comic-all-chapters div.mobile-chapter-grid a',
        '#chapters > div.all-chapter-grid > a',
        '.all-chapter-grid a',
        '.mobile-chapter-grid a'
      ];
      var links = [];
      for (var c = 0; c < candidates.length; c++) {
        var trial = doc.querySelectorAll(candidates[c]);
        if (trial.length > links.length) {
          links = trial;
        }
      }
      for (var i = 0; i < links.length; i++) {
        var a = links[i];
        var href = a.getAttribute('href') || '';
        var name = elText(a);
        if (!href || !name) {
          continue;
        }
        var num = 0;
        // v3: 兼容「第X话」与站点实际用的「334 标题」两种格式
        var m = name.match(/第\s*([0-9.]+)\s*[话話回]/);
        if (!m) {
          m = name.match(/^\s*([0-9]+(?:\.[0-9]+)?)/);
        }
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
      // v3: 优先精确正文图（避免把封面/推荐位混入正文）；旧结构回退到 section 内全部 img
      var imgs = doc.querySelectorAll('img.reading-image, section[data-reader-images] img.reading-image');
      if (imgs.length === 0) {
        var sec = doc.querySelector('section[data-reader-images]');
        imgs = sec ? sec.querySelectorAll('img') : [];
      }
      for (var i = 0; i < imgs.length; i++) {
        var src = imgs[i].getAttribute('src') || imgs[i].getAttribute('data-src') ||
          imgs[i].getAttribute('data-original') || imgs[i].getAttribute('data-lazy-src') || '';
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
