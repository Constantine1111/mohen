/**
 * 看漫画 (www.kanman.com) — 墨痕 JS 插件
 * 契约来源：keiyoushi/extensions-source zh/kanman (Kanman.kt) + PC 全链路实测。
 *  - 列表 API: /api/getsortlist/?orderby=click|date&search_key=&page=&size=48
 *    注意：响应里 total_page 不可靠（首页报 1 但第 2/3 页仍有内容），下架作品留下空洞；
 *    原扩展 4 个 API 页捆一页掩洞，此处同款简化——每 app 页捆 4 个 API 页，整捆全空判停。
 *  - 搜索: 同 API 带 search_key，逐页拉全（关键词列表首空页即止，上限 30 页）
 *  - 详情: 桌面页 og:novel:* meta（author/category/status/update_time）+
 *    div.mhjj .desc-box .content 简介 + div.description h1.title 标题
 *  - 章节: #j_chapter_list li.item（class 含 lock → 🔒 前缀；文档序正序 reverse 后最新在前）
 *  - 页面: /api/getchapterinfov2?comic_id=&chapter_newid= → data.current_chapter.chapter_img_list
 *    （图片 URL 带 auth_key 签名，1 小时有效；fetchPageList 全量解析带回）
 *  - 桌面页才含付费章节（带锁），移动端 API 不返回——因此详情/章节走桌面 HTML
 *  - 无 CF，GET 可直连
 * v2（v0.9.3 筛选，对齐 .kt Filters.kt getFilters）：
 *  - fetchFilterList() 静态声明：排序（人气click/更新date/收藏shoucang）+
 *    Header「搜索时忽略分类」+ 分类 27 项（comic_sort 参数；.kt CategoryFilter 全量）
 *  - fetchSearchManga 接 filters：空关键词无分类 = 对应排序的全量捆页列表；
 *    有关键词或分类 = 逐页拉全首空即止（.kt 同款语义，关键词时忽略分类）
 */

var BASE = 'https://www.kanman.com';
var UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 ' +
  '(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36';
var PAGE_SIZE = 48;
var BUNDLE = 4;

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

/** og:* meta 取值（属性选择器兼容性回退：遍历 meta 标签） */
function metaContent(doc, key) {
  var metas = doc.querySelectorAll('meta');
  for (var i = 0; i < metas.length; i++) {
    if ((metas[i].getAttribute('property') || '') === key) {
      return metas[i].getAttribute('content') || '';
    }
  }
  return '';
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
/** 章节图片缓存（10 分钟；签名 URL 1 小时有效） */
var pageListCache = {};

var source = {
  meta: function () {
    return { id: 200007, name: '看漫画', lang: 'zh', version: 2 };
  },

  /** v2 筛选器声明（对齐 .kt Filters.kt：SortFilter + Header + CategoryFilter，全静态） */
  fetchFilterList: function () {
    var categories = ['热血', '冒险', '搞笑', '战争', '神魔', '悬疑', '社会', '恋爱',
      '吸血', '萝莉', '霸总', '玄幻', '古风', '历史', '漫改', '游戏', '穿越', '科幻',
      '都市', '武侠', '修真', '生活', '动作', '精品', '连载', '完结'];
    var slugs = ['rexue', 'maoxian', 'gaoxiao', 'zhanzhen', 'shenmo', 'xuanyi', 'shehui',
      'lianai', 'xixue', 'luoli', 'bazong', 'xuanhuan', 'gufeng', 'lishi', 'mangai',
      'youxi', 'chuanyue', 'kehuan', 'dushi', 'wuxia', 'xiuzhen', 'shenghuo', 'dongzuo',
      'jingpin', 'lianzai', 'wanjie'];
    var catOptions = [{ label: '全部', value: '' }];
    for (var i = 0; i < slugs.length; i++) {
      catOptions.push({ label: categories[i], value: slugs[i] });
    }
    return Promise.resolve([
      {
        type: 'select', key: 'sort', title: '排序', def: 'click',
        options: [
          { label: '人气', value: 'click' },
          { label: '更新', value: 'date' },
          { label: '收藏', value: 'shoucang' }
        ]
      },
      { type: 'header', key: '', title: '搜索时忽略分类' },
      { type: 'select', key: 'category', title: '分类', def: '', options: catOptions }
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

  /** 单个 API 页 → 漫画数组（v2：category 非空时加 comic_sort 参数） */
  getListPage: function (orderby, keyword, apiPage, category) {
    var sort = category ? '&comic_sort=' + encodeURIComponent(category) : '';
    return this.http(BASE + '/api/getsortlist/?orderby=' + orderby +
      '&search_key=' + encodeURIComponent(keyword || '') +
      sort +
      '&page=' + apiPage + '&size=' + PAGE_SIZE).then(function (r) {
      var raw = JSON.parse(r.body);
      var list = raw && raw.data && raw.data.data ? raw.data.data : [];
      var out = [];
      for (var i = 0; i < list.length; i++) {
        var c = list[i];
        if (!c || !c.comic_id) {
          continue;
        }
        out.push({
          url: BASE + '/' + c.comic_id + '/',
          title: c.comic_name || '',
          thumbnailUrl: httpsFix(c.cover_img || '')
        });
      }
      return out;
    });
  },

  /** 全列表：4 个 API 页捆一 app 页（掩下架空洞），整捆全空判停 */
  fetchBundle: function (orderby, page) {
    var self = this;
    var start = (page - 1) * BUNDLE + 1;
    var seen = {};
    var out = [];
    function fetchOne(offset) {
      if (offset >= BUNDLE) {
        return Promise.resolve();
      }
      return self.getListPage(orderby, '', start + offset).then(function (items) {
        for (var i = 0; i < items.length; i++) {
          if (!seen[items[i].url]) {
            seen[items[i].url] = true;
            out.push(items[i]);
          }
        }
        return fetchOne(offset + 1);
      });
    }
    return fetchOne(0).then(function () {
      mochen.log('bundle ok(' + orderby + ' p' + page + '): ' + out.length + ' 条' +
        (out.length === 0 ? '（空捆，末页）' : ''));
      return { mangas: out, hasNextPage: out.length > 0 };
    });
  },

  fetchPopularManga: function (page) {
    return this.fetchBundle('click', page);
  },

  fetchLatestUpdates: function (page) {
    return this.fetchBundle('date', page);
  },

  /** v2 搜索 + 筛选（对齐 .kt getSearchMangaList）：
   *  空 q 且无分类 → 全量捆页列表（fetchBundle，走所选排序）；
   *  有 q 或分类 → 逐页拉全首空即止（关键词时忽略分类，上限 30 个 API 页） */
  fetchSearchManga: function (page, query, filters) {
    var self = this;
    var q = String(query || '').trim();
    var f = filters || {};
    var sort = f.sort || 'click';
    var category = q ? '' : (f.category || '');
    if (!q && !category) {
      return this.fetchBundle(sort, page);
    }
    var out = [];
    var seen = {};
    function fetchOne(apiPage) {
      if (apiPage > 30) {
        return Promise.resolve();
      }
      return self.getListPage(sort, q, apiPage, category).then(function (items) {
        if (items.length === 0) {
          return Promise.resolve();
        }
        for (var i = 0; i < items.length; i++) {
          if (!seen[items[i].url]) {
            seen[items[i].url] = true;
            out.push(items[i]);
          }
        }
        return fetchOne(apiPage + 1);
      });
    }
    return fetchOne(1).then(function () {
      mochen.log('search ok(' + sort + (category ? '/' + category : '') +
        (q ? '/' + q : '') + '): ' + out.length + ' 条（已拉全）');
      return { mangas: out, hasNextPage: false };
    });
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

  metaContent: function (doc, key) {
    var metas = doc.querySelectorAll('meta');
    for (var i = 0; i < metas.length; i++) {
      if ((metas[i].getAttribute('property') || '') === key) {
        return metas[i].getAttribute('content') || '';
      }
    }
    return '';
  },

  fetchMangaDetails: function (manga) {
    return this.detailHtml(manga.url).then(function (html) {
      var doc = parseHtml(html);
      var out = {
        url: manga.url,
        title: elText(firstOf(doc, 'div.description h1.title')) || manga.title,
        author: '',
        artist: '',
        description: '',
        genre: [],
        status: 0,
        thumbnailUrl: manga.thumbnailUrl || ''
      };
      var author = metaContent(doc, 'og:novel:author');
      if (author) {
        out.author = author;
      }
      var image = metaContent(doc, 'og:image');
      if (image) {
        out.thumbnailUrl = httpsFix(toAbs(image, BASE));
      }
      var status = metaContent(doc, 'og:novel:status');
      if (status.indexOf('连载') >= 0) {
        out.status = 1;
      } else if (status.indexOf('完结') >= 0) {
        out.status = 2;
      }
      var category = metaContent(doc, 'og:novel:category');
      if (category) {
        var parts = category.split(',');
        for (var g = 0; g < parts.length; g++) {
          var word = parts[g].trim();
          if (word) {
            out.genre.push(word);
          }
        }
      }
      out.description = elText(firstOf(doc, 'div.mhjj .desc-box .content')) ||
        elText(firstOf(doc, 'div.mhjj'));
      mochen.log('detail ok: ' + out.title + ' / ' + out.author +
        ' / ' + (out.status === 2 ? '完结' : out.status === 1 ? '连载' : '未知'));
      return out;
    });
  },

  fetchChapterList: function (manga) {
    return this.detailHtml(manga.url).then(function (html) {
      var doc = parseHtml(html);
      var out = [];
      var items = doc.querySelectorAll('#j_chapter_list li.item');
      for (var i = 0; i < items.length; i++) {
        var li = items[i];
        var a = firstOf(li, 'a');
        if (!a) {
          continue;
        }
        var href = a.getAttribute('href') || '';
        var name = elText(firstOf(li, 'p.name'));
        if (!href || !name) {
          continue;
        }
        var locked = (li.getAttribute('class') || '').indexOf('lock') >= 0;
        var num = 0;
        var m = name.match(/第\s*([0-9.]+)\s*[话話回]/);
        if (m) {
          num = parseFloat(m[1]) || 0;
        } else {
          num = i + 1;
        }
        out.push({
          url: toAbs(href, BASE),
          name: (locked ? '🔒 ' : '') + name,
          dateUpload: 0,
          chapterNumber: num
        });
      }
      out.reverse();
      // 页面只标注整书更新时间，挂到最新一章
      var um = metaContent(doc, 'og:novel:update_time');
      if (um && out.length) {
        var ts = Date.parse(um);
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
    var m = curl.match(/\/(\d+)\/([^\/?]+)\.html/);
    if (!m) {
      return Promise.reject(new Error('章节地址无法解析: ' + curl));
    }
    return this.http(BASE + '/api/getchapterinfov2?comic_id=' + m[1] +
      '&chapter_newid=' + m[2]).then(function (r) {
      var raw = JSON.parse(r.body);
      var imgs = raw && raw.data && raw.data.current_chapter &&
        raw.data.current_chapter.chapter_img_list ?
        raw.data.current_chapter.chapter_img_list : [];
      if (imgs.length === 0) {
        throw new Error('该章节无图片（可能为付费/锁定章节）: ' + curl);
      }
      var out = [];
      for (var i = 0; i < imgs.length; i++) {
        out.push({
          index: i,
          url: curl,
          imageUrl: httpsFix(imgs[i])
        });
      }
      pageListCache[curl] = { pages: out, at: Date.now() };
      mochen.log('pages ok: ' + out.length + ' 页（签名图全量带回）');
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

