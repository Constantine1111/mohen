/**
 * 包子漫画 (baozimh.org) — 墨痕 v1 新插件（优质日漫源，繁中）
 * 契约来源：keiyoushi baozimhorg 扩展（GoDa 架构）+ PC 实测（2026-12-08 全链路探针 PASS）：
 *  - 人气: /hots/page/N、最新: /newss/page/N（.container > .cardlist .pb-2 a 卡片）
 *  - 搜索: /s/{q}?page=N（同一卡片结构）；空关键词筛选: {genre}/page/N（/manga-genre/jp 等，37 项动态抓取）
 *  - 详情: /manga/{slug}（h1 标题+状态徽标、作者/分类/标签行、#mangachapters data-mid、img.object-cover 封面）
 *  - 章节: api-get-v3.mgsearcher.com/api/manga/get?mid=&mode=all（JSON，按 order 升序 → 反转为新→旧）
 *  - 页图: api-get-v3.mgsearcher.com/api/v2/chapter/getinfo?m=&c= → data.info.images.images
 *    为混淆串（J7r…nQ），解码管线：掐头去尾 → 按 kD/W4s 三段重排 part3+part1+part2 →
 *    每 7 字符一组奇数组反转 → 自定义字母表映射回标准 base64url → base64 解码 → UTF-8 JSON
 *    （真实数据验证：75 图全解出，解码器 JS 移植 PASS）
 *  - 图片 CDN: c-nd2-1.6wm.top / c-nc-1.6wm.top（列表封面为绝对 URL 直出）
 *  - 限流: 主站与 API 各保持 ≥250ms 间隔（源站对高频敏感）
 * 约定：脚本顶层定义 source 对象；方法集与 CatalogueSource 对齐。
 */

var BASE = 'https://baozimh.org';
var API = 'https://api-get-v3.mgsearcher.com';
var CDN = 'https://c-nd2-1.6wm.top';
var UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36';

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

/** 请求节流：主站与 API 统一 >=250ms 队列化间隔 */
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

/** 详情页 HTML 缓存（fetchMangaDetails/fetchChapterList/mid 共用一次抓取，10 分钟） */
var detailCache = {};

/** v2 分类缓存（hots 页 h2 面板 37 项，会话级） */
var genreCache = null;

/**
 * 章节图混淆串解码（对齐 baozimhorg ChapterImageDecoder.kt，真实数据验证 PASS）：
 * strip J7r/nQ → 三段重排(part3+part1+part2) → 7 字符组奇数反转 → 字母表映射 → base64url → UTF-8 JSON
 */
var DEC_STD = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';
var DEC_CUSTOM = '_-9876543210abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ';
var DEC_TABLE = {};
(function () {
  for (var i = 0; i < DEC_CUSTOM.length; i++) {
    DEC_TABLE[DEC_CUSTOM.charAt(i)] = DEC_STD.charAt(i);
  }
})();

function decodeImages(input) {
  if (!input || input.indexOf('J7r') !== 0 ||
      input.lastIndexOf('nQ') !== input.length - 2) {
    throw new Error('未知的章节数据格式');
  }
  var body = input.slice(3, input.length - 2);
  var payloadLen = body.length - 2 - 3; /* kD + W4s */
  if (payloadLen <= 0) {
    throw new Error('未知的章节数据格式');
  }
  /* Kotlin 原序：aLen=part3 长（/3），bLen=part1 长，cLen=part2 长（余量） */
  var aLen = Math.floor(payloadLen / 3);
  var bLen = Math.floor((payloadLen - aLen) / 2);
  var cLen = payloadLen - aLen - bLen;
  var part1 = body.slice(0, bLen);
  var marker1 = body.slice(bLen, bLen + 2);
  var part2 = body.slice(bLen + 2, bLen + 2 + cLen);
  var marker2 = body.slice(bLen + 2 + cLen, bLen + 2 + cLen + 3);
  var part3 = body.slice(bLen + 2 + cLen + 3);
  if (marker1 !== 'kD' || marker2 !== 'W4s' || part3.length !== aLen) {
    throw new Error('未知的章节数据格式');
  }
  var reordered = part3 + part1 + part2;
  var uz = '';
  for (var i = 0, block = 0; i < reordered.length; i += 7, block++) {
    var chunk = reordered.slice(i, Math.min(i + 7, reordered.length));
    uz += block % 2 === 1 ? chunk.split('').reverse().join('') : chunk;
  }
  var std = '';
  for (var j = 0; j < uz.length; j++) {
    var mapped = DEC_TABLE[uz.charAt(j)];
    if (!mapped) {
      throw new Error('无效的章节数据字符');
    }
    std += mapped;
  }
  var pad = (4 - (std.length % 4)) % 4;
  var b64 = std.replace(/-/g, '+').replace(/_/g, '/') + '===='.slice(0, pad);
  var bin = atob(b64);
  var bytes = new Uint8Array(bin.length);
  for (var k = 0; k < bin.length; k++) {
    bytes[k] = bin.charCodeAt(k);
  }
  return new TextDecoder('utf-8').decode(bytes);
}

function statusOf(text) {
  if (text === '連載中' || text === '连载中' || text === 'Ongoing') {
    return 1;
  }
  if (text === '完結' || text === '完结' || text === 'Finished') {
    return 2;
  }
  return 0;
}

/** 元素自身文本（排除子元素，对齐 Jsoup ownText——h1 标题不含状态徽标） */
function ownText(el) {
  if (!el) {
    return '';
  }
  var out = '';
  var nodes = el.childNodes;
  for (var i = 0; i < nodes.length; i++) {
    if (nodes[i].nodeType === 3) {
      out += nodes[i].nodeValue || '';
    }
  }
  return out.replace(/\s+/g, ' ').trim();
}

var source = {
  meta: function () {
    return { id: 100104, name: '包子漫画', lang: 'zh', version: 2 };
  },

  /** 图片请求头（封面/正文图 CDN） */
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
        'Accept-Language': 'zh-TW,zh;q=0.9',
        'Referer': BASE + '/'
      });
    }).then(function (r) {
      if (r.status === 200) {
        return r;
      }
      throw new Error('HTTP ' + r.status + ' ' + url);
    });
  },

  /** 卡片列表解析（人气/最新/搜索/分类筛选共用） */
  fetchCards: function (url) {
    var self = this;
    return this.http(url).then(function (r) {
      var doc = parseHtml(r.body);
      var out = [];
      var items = doc.querySelectorAll('.container > .cardlist .pb-2 a');
      for (var i = 0; i < items.length; i++) {
        var a = items[i];
        var h3 = a.querySelector('h3');
        var title = h3 ? elText(h3) : '';
        var href = a.getAttribute('href') || '';
        if (!title || href.indexOf('/manga/') !== 0) {
          continue;
        }
        var slug = href.replace(/^\/manga\//, '').replace(/\/+$/, '');
        var img = a.querySelector('img');
        var thumb = img ? (img.getAttribute('src') || '') : '';
        if (thumb.indexOf('url=') >= 0) {
          var qm = thumb.match(/[?&]url=([^&]+)/);
          thumb = qm ? decodeURIComponent(qm[1]) : thumb;
        }
        out.push({
          url: slug,
          title: title,
          thumbnailUrl: thumb
        });
      }
      var hasNext = !!firstOf(doc, 'a[aria-label="下一頁"] button') ||
        !!firstOf(doc, 'a[aria-label="NEXT"] button');
      mochen.log('list ok: ' + out.length + ' 条' + (hasNext ? '，有下一页' : '，末页'));
      return { mangas: out, hasNextPage: hasNext };
    });
  },

  fetchPopularManga: function (page) {
    return this.fetchCards(BASE + '/hots/page/' + page);
  },

  fetchLatestUpdates: function (page) {
    return this.fetchCards(BASE + '/newss/page/' + page);
  },

  /** v2 分类动态抓取（hots 页「漫畫類型」面板 37 项：题材 + 标签混排，单下拉） */
  fetchFilterList: function () {
    var buildDefs = function (options) {
      var defs = [];
      if (options && options.length) {
        defs.push({ type: 'header', key: '', title: '分类筛选（搜索文本时无效）' });
        defs.push({
          type: 'select', key: 'cat', title: '分类', def: options[0].value,
          options: options
        });
      }
      return defs;
    };
    if (genreCache) {
      return Promise.resolve(buildDefs(genreCache));
    }
    return this.http(BASE + '/hots/page/1').then(function (r) {
      var doc = parseHtml(r.body);
      var h2 = firstOf(doc, 'h2');
      var box = h2 && h2.parentElement ? h2.parentElement.parentElement : null;
      var options = [];
      if (box) {
        var links = box.querySelectorAll('a');
        var seen = {};
        for (var i = 0; i < links.length; i++) {
          var a = links[i];
          var text = elText(a).replace(/^#/, '');
          var href = a.getAttribute('href') || '';
          if (!text || !href || href.charAt(0) !== '/' || seen[href]) {
            continue;
          }
          seen[href] = true;
          options.push({ label: text, value: href });
        }
      }
      genreCache = options;
      mochen.log('分类抓取 ok: ' + options.length + ' 项');
      return buildDefs(options);
    }).catch(function (e) {
      mochen.log('分类抓取失败: ' + String((e && e.message) || e));
      return buildDefs(null);
    });
  },

  /** 搜索：关键词 → /s/{q}?page=N；空关键词 → {分类}/page/N（GoDa UriPartFilter 语义） */
  fetchSearchManga: function (page, query, filters) {
    var q = String(query || '').trim();
    if (q) {
      return this.fetchCards(BASE + '/s/' + encodeURIComponent(q) + '?page=' + page);
    }
    var f = filters || {};
    var cat = f.cat || '/manga';
    return this.fetchCards(BASE + cat + '/page/' + page);
  },

  detailHtml: function (slug) {
    var hit = detailCache[slug];
    if (hit && Date.now() - hit.at < 600000) {
      return Promise.resolve(hit.html);
    }
    return this.http(BASE + '/manga/' + slug).then(function (r) {
      detailCache[slug] = { html: r.body, at: Date.now() };
      return r.body;
    });
  },

  /** 详情页 mid（#mangachapters data-mid；GoDa memo 等价物，会话缓存） */
  midOf: function (slug) {
    var hit = detailCache[slug];
    if (hit && hit.mid) {
      return Promise.resolve(hit.mid);
    }
    return this.detailHtml(slug).then(function (html) {
      var m = html.match(/id="mangachapters"[^>]*data-mid="(\d+)"/);
      if (!m) {
        throw new Error('未找到 mangaId（作品可能已下架）');
      }
      detailCache[slug].mid = m[1];
      return m[1];
    });
  },

  /** 详情（对齐 GoDa parseMangaDetails：h1+状态、兄弟行作者/分类/标签、P 简介、object-cover 封面） */
  fetchMangaDetails: function (manga) {
    var slug = String(manga.url || '').replace(/^\/manga\//, '').replace(/\/+$/, '');
    return this.detailHtml(slug).then(function (html) {
      var doc = parseHtml(html);
      var main = firstOf(doc, 'main');
      var h1 = main ? firstOf(main, 'h1') : null;
      var out = {
        url: slug,
        title: manga.title || '',
        author: '',
        artist: '',
        description: '',
        genre: [],
        status: 0,
        thumbnailUrl: manga.thumbnailUrl || ''
      };
      if (h1) {
        out.title = ownText(h1) || out.title;
        var badge = h1.children.length ? elText(h1.children[0]) : '';
        out.status = statusOf(badge);
        /** GoDa 位置化布局：parent2.children[1]=作者行 [2]=分类行 [3]=标签行 [4]=P 简介 */
        var parent2 = h1.parentElement ? h1.parentElement.parentElement : null;
        if (parent2) {
          var els = parent2.children;
          if (els.length > 1) {
            var authorLinks = els[1].querySelectorAll('a');
            var authors = [];
            for (var j = 0; j < authorLinks.length; j++) {
              var at = elText(authorLinks[j]).replace(/\s*,\s*$/, '');
              if (at) {
                authors.push(at);
              }
            }
            out.author = authors.join(', ');
          }
          if (els.length > 2) {
            var genreLinks = els[2].querySelectorAll('a');
            for (var k = 0; k < genreLinks.length; k++) {
              var gt = elText(genreLinks[k]).replace(/\s*,\s*$/, '');
              if (gt) {
                out.genre.push(gt);
              }
            }
          }
          if (els.length > 3) {
            var tagLinks = els[3].querySelectorAll('a');
            for (var t = 0; t < tagLinks.length; t++) {
              var tt = elText(tagLinks[t]).replace(/^#/, '');
              if (tt) {
                out.genre.push(tt);
              }
            }
          }
          if (els.length > 4 && els[4].tagName === 'P') {
            out.description = elText(els[4]);
          }
        }
      }
      var cover = firstOf(doc, 'img.object-cover');
      if (cover) {
        var cs = cover.getAttribute('src') || '';
        if (cs) {
          out.thumbnailUrl = cs.indexOf('http') === 0 ? cs : BASE + cs;
        }
      }
      mochen.log('detail ok: ' + out.title + ' / ' + out.author +
        ' / 状态 ' + out.status + ' / 标签 ' + out.genre.length);
      return out;
    });
  },

  /** 章节（API JSON，order 升序 → 反转为新→旧；url 携带 mid/cid 供页图解包） */
  fetchChapterList: function (manga) {
    var slug = String(manga.url || '').replace(/^\/manga\//, '').replace(/\/+$/, '');
    var self = this;
    return this.midOf(slug).then(function (mid) {
      return self.http(API + '/api/manga/get?mid=' + mid + '&mode=all').then(function (r) {
        var dto = JSON.parse(r.body);
        var chapters = (dto && dto.data && dto.data.chapters) || [];
        var out = [];
        for (var i = chapters.length - 1; i >= 0; i--) {
          var c = chapters[i];
          var attrs = c.attributes || {};
          var name = attrs.title || '';
          if (!name) {
            continue;
          }
          var num = 0;
          var m = name.match(/(\d+(?:\.\d+)?)/);
          if (m) {
            num = parseFloat(m[1]) || 0;
          }
          out.push({
            url: mid + '/' + c.id,
            name: name,
            dateUpload: attrs.updatedAt ? Math.floor(Date.parse(attrs.updatedAt) / 1000) || 0 : 0,
            chapterNumber: num
          });
        }
        mochen.log('chapters ok: ' + out.length + ' 章' +
          (out.length ? '，最新: ' + out[0].name : ''));
        return out;
      });
    });
  },

  /** 页图（API getinfo → 混淆串解码 → JSON 图列表，单请求全量带回） */
  fetchPageList: function (chapter) {
    var parts = String(chapter.url || '').split('/');
    var mid = parts[0];
    var cid = parts[1];
    if (!mid || !cid) {
      return Promise.reject(new Error('章节地址无效，请刷新详情'));
    }
    return this.http(API + '/api/v2/chapter/getinfo?m=' + mid + '&c=' + cid)
      .then(function (r) {
        var dto = JSON.parse(r.body);
        var obf = dto && dto.data && dto.data.info && dto.data.info.images &&
          dto.data.info.images.images;
        if (!obf) {
          throw new Error('章节内容为空');
        }
        var imgs = JSON.parse(decodeImages(obf));
        var pages = [];
        for (var i = 0; i < imgs.length; i++) {
          var u = imgs[i].url || '';
          if (!u) {
            continue;
          }
          pages.push({
            index: pages.length,
            url: '',
            imageUrl: u.indexOf('http') === 0 ? u : CDN + u
          });
        }
        if (!pages.length) {
          throw new Error('章节数据解码为空');
        }
        mochen.log('pages ok: ' + pages.length + ' 页（已解码）');
        return pages;
      });
  }
};
