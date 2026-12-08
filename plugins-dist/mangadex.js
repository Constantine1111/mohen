/**
 * MangaDex (api.mangadex.org) — 墨痕 JS 插件（v2）
 * 从原生 MangaDexSource.ets 移植（JSON API，无需鉴权）：
 *  - 列表: /manga?limit=20&offset&order[followedCount|latestUploadedChapter|relevance]=desc
 *  - 详情: /manga/{id}?includes[]=cover_art&includes[]=author
 *  - 章节: /manga/{id}/feed?limit=500&offset（翻页拉全，guard 20）+ zh/zh-hk/en
 *  - 页面: /at-home/server/{chapterId} -> baseUrl + data|dataSaver
 *  - 封面: uploads.mangadex.org/covers/{mangaId}/{fileName}.256.jpg
 * v2 契约（对齐 keiyoushi .kt Filters.kt，务实子集，Group/TriState 不支持）：
 *  - fetchFilterList() 静态声明：作者 text + 仅有可用章节 checkbox +
 *    内容分级/连载状态/排序 select（.kt 为 CheckBoxGroup/SortFilter，此处展平单选）
 *  - fetchSearchManga 接 filters：作者名经 /author?name= 解析 UUID（精确名优先，
 *    .kt 同款缓存）→ authorOrArtist；排序默认 relevance（.kt Selection(5)）
 * 约定：脚本顶层定义 source 对象；方法集与 CatalogueSource 对齐。
 */

var API = 'https://api.mangadex.org';
var COVERS = 'https://uploads.mangadex.org/covers';
var PAGE_SIZE = 20;
var FEED_LIMIT = 500;
var UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36';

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

function pickLocalized(map) {
  var priority = ['zh', 'zh-hk', 'en'];
  for (var i = 0; i < priority.length; i++) {
    var v = map ? map[priority[i]] : null;
    if (typeof v === 'string' && v !== '') {
      return v;
    }
  }
  if (map) {
    for (var k in map) {
      if (Object.prototype.hasOwnProperty.call(map, k)) {
        var vv = map[k];
        if (typeof vv === 'string' && vv !== '') {
          return vv;
        }
      }
    }
  }
  return '';
}

function findRel(entity, type) {
  var rels = (entity && entity.relationships) || [];
  for (var i = 0; i < rels.length; i++) {
    if (rels[i].type === type) {
      return rels[i];
  }
  }
  return null;
}

function coverUrlOf(entity) {
  var rel = findRel(entity, 'cover_art');
  if (!rel || !rel.attributes || !rel.attributes.fileName) {
    return '';
  }
  return COVERS + '/' + entity.id + '/' + rel.attributes.fileName + '.256.jpg';
}

function statusToNum(s) {
  if (s === 'ongoing') {
    return 1;
  }
  if (s === 'completed') {
    return 2;
  }
  if (s === 'hiatus') {
    return 6;
  }
  if (s === 'cancelled' || s === 'rejected') {
    return 5;
  }
  return 0;
}

function genresOf(attrs) {
  var names = [];
  var tags = (attrs && attrs.tags) || [];
  for (var i = 0; i < tags.length; i++) {
    var name = pickLocalized(tags[i].attributes ? tags[i].attributes.name : null);
    if (name !== '') {
      names.push(name);
    }
  }
  return names;
}

function uuidFromUrl(url) {
  var parts = String(url).split('/');
  return parts[parts.length - 1];
}

/** 作者名 → MangaDex UUID 缓存（.kt ConcurrentHashMap 同款语义） */
var authorIdCache = {};

function resolveAuthorId(self, name) {
  var key = name.toLowerCase();
  if (authorIdCache[key]) {
    return Promise.resolve(authorIdCache[key]);
  }
  return self.httpJson(API + '/author?limit=20&name=' + encodeURIComponent(name))
    .then(function (raw) {
      var data = (raw && raw.data) || [];
      var hit = null;
      for (var i = 0; i < data.length; i++) {
        var attrs = data[i].attributes || {};
        if (typeof attrs.name === 'string' && attrs.name.toLowerCase() === key) {
          hit = data[i];
          break;
        }
      }
      if (!hit && data.length > 0) {
        hit = data[0];
      }
      if (!hit) {
        throw new Error('未找到作者: ' + name);
      }
      authorIdCache[key] = hit.id;
      return hit.id;
    });
}

function entityToManga(entity) {
  return {
    url: 'https://mangadex.org/title/' + entity.id,
    title: pickLocalized(entity.attributes.title),
    thumbnailUrl: coverUrlOf(entity)
  };
}

var source = {
  meta: function () {
    return { id: 200002, name: 'MangaDex', lang: 'multi', version: 2 };
  },

  /** v2 筛选器声明（.kt Filters.kt 务实子集，全静态） */
  fetchFilterList: function () {
    return Promise.resolve([
      { type: 'text', key: 'author', title: '作者', def: '', hint: '作者名，如 ONE、峰浪りょう' },
      { type: 'checkbox', key: 'hasChapters', title: '仅有可用章节', def: false },
      {
        type: 'select', key: 'contentRating', title: '内容分级', def: 'safe,suggestive',
        options: [
          { label: '常规', value: 'safe,suggestive' },
          { label: '含成人向', value: 'safe,suggestive,erotica' },
          { label: '全部（含限制级）', value: 'safe,suggestive,erotica,pornographic' }
        ]
      },
      {
        type: 'select', key: 'status', title: '连载状态', def: '',
        options: [
          { label: '全部', value: '' },
          { label: '连载中', value: 'ongoing' },
          { label: '已完结', value: 'completed' },
          { label: '休刊', value: 'hiatus' },
          { label: '已腰斩', value: 'cancelled' }
        ]
      },
      {
        type: 'select', key: 'sort', title: '排序', def: 'relevance',
        options: [
          { label: '字母序', value: 'title' },
          { label: '最新上传', value: 'latestUploadedChapter' },
          { label: '关注数', value: 'followedCount' },
          { label: '创建时间', value: 'createdAt' },
          { label: '更新时间', value: 'updatedAt' },
          { label: '相关度', value: 'relevance' },
          { label: '年份', value: 'year' },
          { label: '评分', value: 'rating' }
        ]
      }
    ]);
  },

  reqHeaders: function () {
    return {
      'User-Agent': UA,
      'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8'
    };
  },

  /** GET JSON + 瞬时错误退避重试（5xx/网络层，最多 3 次），全请求经节流队列 */
  httpJson: function (url) {
    var self = this;
    var attempt = 0;
    function once() {
      return throttledRequest(function () {
        return mochen.http.get(url, self.reqHeaders());
      }).then(function (r) {
        if (r.status === 200) {
          return JSON.parse(r.body);
        }
        if (r.status >= 500 && attempt < 3) {
          attempt += 1;
          mochen.log('server ' + r.status + ' retry #' + attempt);
          return sleep(attempt * 1000).then(once);
        }
        throw new Error('HTTP ' + r.status + ' ' + url);
      }, function (e) {
        if (attempt < 3) {
          attempt += 1;
          mochen.log('network error retry #' + attempt + ': ' +
            String((e && e.message) || e));
          return sleep(attempt * 1000).then(once);
        }
        throw e;
      });
    }
    return once();
  },

  fetchMangaList: function (url) {
    return this.httpJson(url).then(function (raw) {
      var out = [];
      var data = (raw && raw.data) || [];
      for (var i = 0; i < data.length; i++) {
        var m = entityToManga(data[i]);
        if (m.title !== '') {
          out.push(m);
        }
      }
      mochen.log('list ok: ' + out.length + ' 条' +
        (data.length >= PAGE_SIZE ? '，有下一页' : '，末页'));
      return { mangas: out, hasNextPage: data.length >= PAGE_SIZE };
    });
  },

  fetchPopularManga: function (page) {
    var offset = (page - 1) * PAGE_SIZE;
    return this.fetchMangaList(API + '/manga?limit=' + PAGE_SIZE + '&offset=' + offset +
      '&order[followedCount]=desc&hasAvailableChapters=true' +
      '&availableTranslatedLanguage[]=zh&availableTranslatedLanguage[]=zh-hk' +
      '&availableTranslatedLanguage[]=en' +
      '&includes[]=cover_art&contentRating[]=safe&contentRating[]=suggestive');
  },

  fetchLatestUpdates: function (page) {
    var offset = (page - 1) * PAGE_SIZE;
    return this.fetchMangaList(API + '/manga?limit=' + PAGE_SIZE + '&offset=' + offset +
      '&order[latestUploadedChapter]=desc&hasAvailableChapters=true' +
      '&availableTranslatedLanguage[]=zh&availableTranslatedLanguage[]=zh-hk' +
      '&availableTranslatedLanguage[]=en' +
      '&includes[]=cover_art&contentRating[]=safe&contentRating[]=suggestive');
  },

  /** v2 搜索 + 筛选（对齐 .kt getSearchMangaList）：
   *  作者 text → /author 解析 UUID → authorOrArtist（精确名优先，缓存）；
   *  分级/状态/排序/仅有可用章节 → 对应查询参数；排序默认 relevance */
  fetchSearchManga: function (page, query, filters) {
    var self = this;
    var q = String(query || '').trim();
    var f = filters || {};
    var offset = (page - 1) * PAGE_SIZE;
    var sort = String(f.sort || 'relevance');
    var ratings = String(f.contentRating || 'safe,suggestive').split(',');
    var url = API + '/manga?limit=' + PAGE_SIZE + '&offset=' + offset +
      '&order[' + encodeURIComponent(sort) + ']=desc&includes[]=cover_art' +
      '&availableTranslatedLanguage[]=zh&availableTranslatedLanguage[]=zh-hk' +
      '&availableTranslatedLanguage[]=en';
    for (var i = 0; i < ratings.length; i++) {
      var r = ratings[i].trim();
      if (r !== '') {
        url += '&contentRating[]=' + r;
      }
    }
    var status = String(f.status || '');
    if (status !== '') {
      url += '&status[]=' + encodeURIComponent(status);
    }
    if (f.hasChapters === true) {
      url += '&hasAvailableChapters=true';
    }
    if (q !== '') {
      url += '&title=' + encodeURIComponent(q);
    }
    var author = String(f.author || '').trim();
    var ready = author !== ''
      ? resolveAuthorId(this, author).then(function (id) {
        return url + '&authorOrArtist=' + id;
      })
      : Promise.resolve(url);
    return ready.then(function (u) {
      mochen.log('search url: ' + u.replace(API, ''));
      return self.fetchMangaList(u);
    });
  },

  fetchMangaDetails: function (manga) {
    var id = uuidFromUrl(manga.url);
    return this.httpJson(API + '/manga/' + id + '?includes[]=cover_art&includes[]=author')
      .then(function (raw) {
        var e = raw.data;
        var out = {
          url: manga.url,
          title: pickLocalized(e.attributes.title) || manga.title,
          author: '',
          artist: '',
          description: pickLocalized(e.attributes.description),
          genre: genresOf(e.attributes),
          status: statusToNum(e.attributes.status),
          thumbnailUrl: coverUrlOf(e) || manga.thumbnailUrl
        };
        var authorRel = findRel(e, 'author');
        if (authorRel && authorRel.attributes && typeof authorRel.attributes.name === 'string') {
          out.author = authorRel.attributes.name;
        }
        mochen.log('detail ok: ' + out.title + ' / ' + out.author);
        return out;
      });
  },

  fetchChapterList: function (manga) {
    var id = uuidFromUrl(manga.url);
    var self = this;
    var out = [];
    var offset = 0;
    function fetchPage() {
      return self.httpJson(API + '/manga/' + id + '/feed?limit=' + FEED_LIMIT + '&offset=' + offset +
        '&order[chapter]=asc&includes[]=scanlation_group&includeExternalUrl=0' +
        '&translatedLanguage[]=zh&translatedLanguage[]=zh-hk&translatedLanguage[]=en' +
        '&contentRating[]=safe&contentRating[]=suggestive&contentRating[]=erotica')
        .then(function (raw) {
          var data = (raw && raw.data) || [];
          for (var i = 0; i < data.length; i++) {
            var ch = data[i];
            var attrs = ch.attributes || {};
            if (attrs.externalUrl) {
              continue;
            }
            var numStr = attrs.chapter === null || attrs.chapter === undefined ? '' : String(attrs.chapter);
            var titleStr = attrs.title === null || attrs.title === undefined ? '' : String(attrs.title);
            var name = numStr !== '' ? '第 ' + numStr + ' 话' : '单话';
            if (titleStr !== '') {
              name = name + ' ' + titleStr;
            }
            var num = numStr === '' ? 0 : parseFloat(numStr);
            out.push({
              url: 'https://mangadex.org/chapter/' + ch.id,
              name: name,
              dateUpload: attrs.publishAt ? Date.parse(attrs.publishAt) : 0,
              chapterNumber: isNaN(num) ? 0 : num
            });
          }
          var total = (raw && typeof raw.total === 'number') ? raw.total : out.length;
          if (data.length < FEED_LIMIT || out.length >= total || offset >= FEED_LIMIT * 20) {
            mochen.log('chapters ok: ' + out.length + ' 章' +
              (out.length ? '，第 1 章: ' + out[0].name : ''));
            return out;
          }
          offset += FEED_LIMIT;
          return fetchPage();
        });
    }
    return fetchPage();
  },

  fetchPageList: function (chapter) {
    var id = uuidFromUrl(chapter.url);
    return this.httpJson(API + '/at-home/server/' + id).then(function (raw) {
      var ch = raw && raw.chapter;
      if (!ch) {
        throw new Error('at-home 无章节信息');
      }
      var files = (ch.data && ch.data.length > 0) ? ch.data : (ch.dataSaver || []);
      var qualityPath = (ch.data && ch.data.length > 0) ? 'data' : 'data-saver';
      var out = [];
      for (var i = 0; i < files.length; i++) {
        out.push({
          index: i,
          url: chapter.url,
          imageUrl: raw.baseUrl + '/' + qualityPath + '/' + ch.hash + '/' + files[i]
        });
      }
      mochen.log('pages ok: ' + out.length + ' 页（图片全量解析）');
      return out;
    });
  },

  /** 图片已在 fetchPageList 全量带回；此处直接回缓存（阅读器逐页调用） */
  fetchPageImage: function (chapter, page) {
    var curl = String((chapter && chapter.url) || '');
    var idx = (page && typeof page.index === 'number') ? page.index : -1;
    var img = (page && page.imageUrl) || '';
    if (img) {
      mochen.log('image ok: ' + img.substring(0, 90));
    } else {
      mochen.log('image miss: 无缓存 ' + curl + '#' + idx);
    }
    return Promise.resolve({ imageUrl: img });
  }
};
