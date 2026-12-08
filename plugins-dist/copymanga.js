/**
 * 拷贝漫画 (copymanga / 拷贝.copy20 系) — 墨痕 JS 插件
 * 从原生 CopyMangaSource.ets 移植（指纹与 copymanga-copy20 扩展 v1.4.57 逐字段对齐）。
 *
 * 域名（v1.4.80 大陆专线族；国际服族全被 TLS 墙掐，勿用）：
 *   1. mapi.copy2000.site —— 唯一实测 netstack/curl 全放行的域，首选
 *   2. www.copy20.com / api.mangacopy.com —— 兜底
 *   注意：api.2026copy/2025copy/manga2025/mapi.copy20 有 TLS 指纹墙；copy4000/5000 风控最严弃用。
 *
 * 请求头（smali 实证）：桌面 Chrome UA + umstring(设备指纹) + source(空) +
 *   authorization: Token(空 token)。无 version/region/platform（多余头触发 210）。
 *
 * 端点（platform 参数除搜索(=2)外全部移除）：
 * - 推荐: /api/v3/recs?pos=3200102&limit&offset       -> results.list[{comic}]
 * - 最新: /api/v3/update/newest?limit&offset           -> results.list[comic]
 * - 搜索: /api/v3/search/comic?limit&offset&q&platform=2
 * - 详情: /api/v3/comic2/{pathWord}                    -> results=comic
 * - 章节: /api/v3/comic/{pathWord}/group/default/chapters?limit=500&offset（5 页拉全）
 * - 页面: /api/v3/comic/{pathWord}/chapter2/{uuid}      -> contents[{url}] + words[] 重排
 *
 * 容错：非 JSON（维护页/CDN 拦截）→ 轮换下一镜像；JSON 但 code!==200（210 风控等
 * 服务端明确拒绝）→ 直抛真实 message 不轮换（避免火上浇油）。
 * 已知限制：未登录读不了付费/锁定章节（is_lock/is_vip），返回空页面由 UI 提示；
 * API 限频约 15 次/分钟；当前 copy2000 处于 IP 黑名单（210），解封后即可用。
 * v2 契约（对齐 keiyoushi .kt Filters.kt）：
 *  - fetchFilterList() 静态声明：Header「输入关键字搜索时，筛选不会生效」+
 *    排序 select（.kt SortFilter 展平：2 字段 × 升降符号内嵌 value，4 选项，
 *    def '-datetime_updated' = .kt Selection(0, false)）+ 题材 select（21 静态）
 *  - fetchSearchManga 接 filters：空 q → GET /api/v3/comics?ordering&theme&limit&offset
 *    （.kt getComics 同款，theme 为空不传参）；有 q → 走原搜索端点（筛选不生效）
 */

var CP_API_MIRRORS = [
  'https://mapi.copy2000.site',
  'https://www.copy20.com',
  'https://api.mangacopy.com'
];
/** 漫画/章节 URL 的构造域（仅拼 URL，不参与请求） */
var CP_SITE = 'https://www.copy20.com';
var CP_PAGE_SIZE = 21;
var CP_CHAPTER_PAGE = 500;
/** 当前镜像下标（成功后固化） */
var cpMirrorIndex = 0;

/** API 公共请求头（smali 实证，勿加多余头） */
function cpApiHeaders() {
  return {
    'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 ' +
      '(KHTML, like Gecko) Chrome/113.0.0.0 Safari/537.36',
    'umstring': 'b4c89ca4104ea9a97750314d791520ac',
    'source': '',
    'authorization': 'Token'
  };
}

function sleep(ms) {
  return new Promise(function (r) {
    setTimeout(r, ms);
  });
}

/** 请求节流：>=300ms 间隔（API 限频约 15 次/分钟，保守些） */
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

var source = {
  meta: function () {
    return { id: 200003, name: '拷贝漫画', lang: 'zh', version: 2 };
  },

  /** v2 筛选器声明（.kt Filters.kt：Header + SortFilter(展平 4 选项) + ThemeFilter 21 项，全静态） */
  fetchFilterList: function () {
    return Promise.resolve([
      { type: 'header', key: '', title: '输入关键字搜索时，筛选不会生效' },
      {
        type: 'select', key: 'sort', title: '排序', def: '-datetime_updated',
        options: [
          { label: '更新时间（新→旧）', value: '-datetime_updated' },
          { label: '更新时间（旧→新）', value: 'datetime_updated' },
          { label: '热度（高→低）', value: '-popular' },
          { label: '热度（低→高）', value: 'popular' }
        ]
      },
      {
        type: 'select', key: 'theme', title: '题材', def: '',
        options: [
          { label: '全部', value: '' },
          { label: '爱情', value: 'aiqing' },
          { label: '欢乐向', value: 'huanlexiang' },
          { label: '冒险', value: 'maoxian' },
          { label: '奇幻', value: 'qihuan' },
          { label: '百合', value: 'baihe' },
          { label: '校园', value: 'xiaoyuan' },
          { label: '科幻', value: 'kehuan' },
          { label: '东方', value: 'dongfang' },
          { label: '耽美', value: 'danmei' },
          { label: '格斗', value: 'gedou' },
          { label: 'TL', value: 'teenslove' },
          { label: '生活', value: 'shenghuo' },
          { label: '轻小说', value: 'qingxiaoshuo' },
          { label: '其他', value: 'qita' },
          { label: '悬疑', value: 'xuanyi' },
          { label: '萌系', value: 'mengxi' },
          { label: '神鬼', value: 'shengui' },
          { label: '职场', value: 'zhichang' },
          { label: '治愈', value: 'zhiyu' },
          { label: '节操', value: 'jiecao' }
        ]
      }
    ]);
  },

  /** 图片请求头（mangafun CDN 无防盗链，桌面 UA 即可；导入时被采集） */
  reqHeaders: function () {
    return {
      'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 ' +
        '(KHTML, like Gecko) Chrome/113.0.0.0 Safari/537.36'
    };
  },

  /** 带容错的 GET：非 JSON 轮换镜像；code!==200 直抛真实 message；尝试上限 = 镜像数×2 */
  http: function (path, attempt) {
    attempt = attempt || 0;
    if (attempt >= CP_API_MIRRORS.length * 2) {
      return Promise.reject(new Error('全部镜像不可用: ' + path));
    }
    return throttledRequest(function () {
      return mochen.http.get(CP_API_MIRRORS[cpMirrorIndex] + path, cpApiHeaders());
    }).then(function (r) {
      if (r.status === 200) {
        return r.body;
      }
      // 网络层/HTTP 层失败 → 轮换镜像
      cpMirrorIndex = (cpMirrorIndex + 1) % CP_API_MIRRORS.length;
      mochen.log('mirror fail ' + r.status + ' → ' + CP_API_MIRRORS[cpMirrorIndex]);
      return source.http(path, attempt + 1);
    });
  },

  /** 解析信封；非 JSON 轮换镜像，code!==200 抛真实 message */
  cpGet: function (path, attempt) {
    attempt = attempt || 0;
    return this.http(path, attempt).then(function (body) {
      var raw = null;
      try {
        raw = JSON.parse(body);
      } catch (e) {
        cpMirrorIndex = (cpMirrorIndex + 1) % CP_API_MIRRORS.length;
        mochen.log('non-JSON body → ' + CP_API_MIRRORS[cpMirrorIndex]);
        return source.cpGet(path, attempt + 1);
      }
      if (raw && typeof raw.code === 'number' && raw.code !== 200) {
        throw new Error('CopyManga API code=' + raw.code + ' ' + (raw.message || 'unknown'));
      }
      return raw;
    });
  },

  comicToManga: function (c) {
    return {
      url: CP_SITE + '/comic/' + (c.path_word || ''),
      title: c.name || '',
      thumbnailUrl: c.cover || '',
      author: c.author && c.author.length && c.author[0].name ? c.author[0].name : '',
      status: c.status && typeof c.status.display === 'string' &&
        c.status.display.indexOf('完结') >= 0 ? 2 : 0
    };
  },

  fetchMangas: function (path, wrapComic) {
    return this.cpGet(path).then(function (raw) {
      var results = raw && raw.results ? raw.results : {};
      var list = results.list || [];
      var out = [];
      for (var i = 0; i < list.length; i++) {
        var m = wrapComic ? list[i].comic : list[i];
        if (m) {
          out.push(source.comicToManga(m));
        }
      }
      mochen.log('list ok: ' + out.length + ' 条');
      return { mangas: out, hasNextPage: out.length >= CP_PAGE_SIZE };
    });
  },

  fetchPopularManga: function (page) {
    var offset = (page - 1) * CP_PAGE_SIZE;
    // recs 推荐位：ranks 端点对被标记 IP 直接 210，recs 宽松
    return this.fetchMangas('/api/v3/recs?pos=3200102&limit=' + CP_PAGE_SIZE +
      '&offset=' + offset, true);
  },

  fetchLatestUpdates: function (page) {
    var offset = (page - 1) * CP_PAGE_SIZE;
    return this.fetchMangas('/api/v3/update/newest?limit=' + CP_PAGE_SIZE +
      '&offset=' + offset, false);
  },

  /** v2 搜索 + 筛选（对齐 .kt getSearchMangaList）：
   *  空 q → /api/v3/comics?ordering（含符号）&theme&limit&offset（.kt getComics）；
   *  有 q → 原搜索端点（筛选不生效，.kt Header 同款提示） */
  fetchSearchManga: function (page, query, filters) {
    var q = String(query || '').trim();
    var offset = (page - 1) * CP_PAGE_SIZE;
    if (q !== '') {
      return this.fetchMangas('/api/v3/search/comic?limit=' + CP_PAGE_SIZE +
        '&offset=' + offset + '&q=' + encodeURIComponent(q) + '&platform=2', false);
    }
    var f = filters || {};
    var ordering = String(f.sort || '-datetime_updated');
    var theme = String(f.theme || '');
    var path = '/api/v3/comics?ordering=' + encodeURIComponent(ordering) +
      (theme !== '' ? '&theme=' + encodeURIComponent(theme) : '') +
      '&limit=' + CP_PAGE_SIZE + '&offset=' + offset;
    mochen.log('filter browse: ' + path);
    return this.fetchMangas(path, false);
  },

  fetchMangaDetails: function (manga) {
    var pathWord = manga.url.split('/').pop();
    var self = this;
    return this.cpGet('/api/v3/comic2/' + pathWord).then(function (raw) {
      var c = raw && raw.results ? raw.results : null;
      if (!c) {
        throw new Error('CopyManga detail missing comic');
      }
      var out = self.comicToManga(c);
      out.artist = out.author;
      out.description = typeof c.brief === 'string' ? c.brief : '';
      var genres = [];
      if (Array.isArray(c.theme)) {
        for (var i = 0; i < c.theme.length; i++) {
          if (c.theme[i] && c.theme[i].name) {
            genres.push(c.theme[i].name);
          }
        }
      }
      out.genre = genres;
      mochen.log('detail ok: ' + out.title + ' / ' + out.author);
      return out;
    });
  },

  /** 「第 xx 话」解析章节号，失败回退 index */
  chapterNumberOf: function (c) {
    var name = typeof c.name === 'string' ? c.name : '';
    var m = name.match(/第\s*(\d+(?:\.\d+)?)/);
    if (m) {
      var n = parseFloat(m[1]);
      if (!isNaN(n)) {
        return n;
      }
    }
    return typeof c.index === 'number' ? c.index : 0;
  },

  fetchChapterList: function (manga) {
    var pathWord = manga.url.split('/').pop();
    var self = this;
    var out = [];
    var offset = 0;
    function fetchPage() {
      return self.cpGet('/api/v3/comic/' + pathWord + '/group/default/chapters?limit=' +
        CP_CHAPTER_PAGE + '&offset=' + offset).then(function (raw) {
        var results = raw && raw.results ? raw.results : {};
        var list = results.list || [];
        for (var i = 0; i < list.length; i++) {
          var c = list[i];
          if (typeof c.uuid !== 'string' || c.uuid === '') {
            continue;
          }
          var name = typeof c.name === 'string' && c.name !== '' ? c.name : c.uuid;
          var created = typeof c.datetime_created === 'string' ? Date.parse(c.datetime_created) : 0;
          out.push({
            url: CP_SITE + '/comic/' + pathWord + '/chapter/' + c.uuid,
            name: name,
            dateUpload: isNaN(created) ? 0 : created,
            chapterNumber: self.chapterNumberOf(c)
          });
        }
        if (list.length < CP_CHAPTER_PAGE || offset >= CP_CHAPTER_PAGE * 4) {
          mochen.log('chapters ok: ' + out.length + ' 章' +
            (out.length ? '，第 1 章: ' + out[0].name : ''));
          return out;
        }
        offset += CP_CHAPTER_PAGE;
        return fetchPage();
      });
    }
    return fetchPage();
  },

  fetchPageList: function (chapter) {
    var parts = chapter.url.split('/');
    var uuid = parts[parts.length - 1];
    var pathWord = parts[parts.length - 3];
    return this.cpGet('/api/v3/comic/' + pathWord + '/chapter2/' + uuid).then(function (raw) {
      var results = raw && raw.results ? raw.results : {};
      if (!results.chapter) {
        if (results.is_lock || results.is_vip) {
          throw new Error('该章节为付费/锁定章节，需要登录');
        }
        return [];
      }
      var contents = results.chapter.contents || [];
      var words = results.chapter.words || [];
      // 按 words 重排显示顺序：words[i] 为 contents[i] 的显示位
      var ordered = contents.slice();
      if (words.length === contents.length) {
        var slots = [];
        var placed = true;
        for (var i = 0; i < contents.length; i++) {
          slots.push(null);
        }
        for (var i2 = 0; i2 < contents.length; i2++) {
          var pos = words[i2];
          if (pos < 0 || pos >= contents.length || slots[pos] !== null) {
            placed = false;
            break;
          }
          slots[pos] = contents[i2];
        }
        if (placed) {
          ordered = slots;
        }
      }
      var out = [];
      for (var i3 = 0; i3 < ordered.length; i3++) {
        var img = ordered[i3] && ordered[i3].url ? ordered[i3].url : '';
        if (img === '') {
          continue;
        }
        out.push({ index: out.length, url: chapter.url, imageUrl: img });
      }
      mochen.log('pages ok: ' + out.length + ' 页（words 重排）');
      return out;
    });
  },

  /** 图片已在 fetchPageList 全量带回；此处直接回（阅读器逐页调用） */
  fetchPageImage: function (chapter, page) {
    var img = (page && page.imageUrl) || '';
    if (img) {
      mochen.log('image ok: ' + img.substring(0, 90));
    } else {
      mochen.log('image miss: 无缓存');
    }
    return Promise.resolve({ imageUrl: img });
  }
};
