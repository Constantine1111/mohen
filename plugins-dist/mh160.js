/**
 * 漫画160 (mh160mh.com) — 墨痕 JS 插件（v0.6）
 * 从原生 Manga160Source.ets 移植（晴天 CMS / qTcms 模板）：
 *  - 人气/最新: m.mh160mh.com/kanmanhua/zaixian_hit|recent.html -> .itemBox（单页）
 *  - 搜索: www.mh160mh.com/statics/searchelxt1e1.aspx?key=&page=（CF 挑战时宿主
 *    execHttp 自动转 Web 导航通过，插件无感拿到 200 真实页）
 *  - 详情: www.mh160mh.com/kanmanhua/{id}/ -> .mh-date-info-name h4 a 标题 /
 *    .mh-date-bgpic img 封面 / 作者：&lt;em&gt; / 状态：&lt;em&gt; / #workint 简介
 *  - 章节: 同详情页 -> ul[id^=mh-chapter-list-ol] li a（最新在前，reverse 升序）
 *  - 页面: qTcms_S_m_murl_e = base64("$qingtiandy$" 分隔图片路径)；
 *    qTcms_S_p_id>542724 取 CDNS[pid%5]，否则 mhpic6；/ 开头走 CDN+逐段编码，
 *    否则 /statics/pic/?p= 代理
 *  - 防盗链（踩坑 #21）：正文图与封面必须带 mh160 域 Referer（reqHeaders 提供，
 *    导入时宿主采集为图片请求头）
 * v2（v0.9.3 筛选，对齐 .kt Mh160.kt CategoryFilter + parseCategoryPage）：
 *  - fetchFilterList() 静态声明：分类 68 项扁平单选（.kt 全量 slug 表；
 *    「全部分类」=空 → 回落 zaixian_hit.html 热榜，.kt 同款）
 *  - fetchSearchManga 接 filters：空关键词 → m 站 /kanmanhua/{slug}/（补尾斜杠
 *    防 301）解析 #listbody li（a.ImgA 链接+图 / a.txtA 标题，单页 hasNext=false，
 *    无限滚动分页在 JS 内不展开——.kt hasNextPage=false 同款）；
 *    有关键词 → 原 searchelxt1e1.aspx 搜索不变
 * 约定：脚本顶层定义 source 对象；方法集与 CatalogueSource 对齐。
 */

var M160_WWW = 'https://www.mh160mh.com';
var M160_M = 'https://m.mh160mh.com';
var CDNS = [
  'https://mhpic5er.tgmhfc.uk',
  'https://mhpic789-5.tgmhfc.uk',
  'https://mhpic7fr.tgmhfc.uk',
  'https://mhpicwt.tgmhfc.uk',
  'https://mhpicwx.tgmhfc.uk'
];
var CDN_OLD = 'https://mhpic6.tgmhfc.uk';
var PID_THRESHOLD = 542724;
var PAGE_SEP = '$qingtiandy$';
var UA = 'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36';

function sleep(ms) {
  return new Promise(function (r) {
    setTimeout(r, ms);
  });
}

/** 请求节流：>=300ms 间隔（队列化），防高频 403/429 */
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

/** 去除标签与常见实体，压平空白 */
function stripHtml(input) {
  return String(input)
    .replace(/<[^>]+>/g, '')
    .replace(/&nbsp;/g, ' ')
    .replace(/&amp;/g, '&')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/\s+/g, ' ')
    .trim();
}

/** base64 -> UTF-8 字符串（atob latin1 -> Uint8Array -> TextDecoder） */
function b64ToUtf8(b64) {
  var bin = atob(b64);
  var bytes = new Uint8Array(bin.length);
  for (var i = 0; i < bin.length; i++) {
    bytes[i] = bin.charCodeAt(i);
  }
  return new TextDecoder('utf-8').decode(bytes);
}

/** 对 /a/b/中文/0.jpg 这类路径做逐段百分号编码（保留 / 结构） */
function encodePath(path) {
  var segs = String(path).split('/');
  var encoded = [];
  for (var i = 0; i < segs.length; i++) {
    encoded.push(encodeURIComponent(segs[i]));
  }
  return encoded.join('/');
}

/** 「第2季359话」类名称取话数；解析失败回退 0 */
function chapterNumberOf(name) {
  var m = String(name).match(/(\d+(?:\.\d+)?)\s*[话話]/);
  if (m) {
    var n = parseFloat(m[1]);
    if (!isNaN(n)) {
      return n;
    }
  }
  return 0;
}

/** 解析 .itemBox 列表块（移动版人气/最新/搜索结果通用结构） */
function parseItemBoxes(html) {
  var out = [];
  var blocks = String(html).split('class="itemBox"');
  for (var i = 1; i < blocks.length; i++) {
    var block = blocks[i];
    var titleM = block.match(/class="title"\s*>([^<]*)<\/a>/);
    if (!titleM || titleM[1].trim() === '') {
      continue;
    }
    var hrefM = block.match(/href="(\/kanmanhua\/[A-Za-z0-9]+\/?)"/);
    if (!hrefM) {
      continue;
    }
    var imgM = block.match(/<img\s+src="([^"]+)"/);
    var cover = imgM ? imgM[1] : '';
    var id = hrefM[1].replace(/^\/kanmanhua\//, '').replace(/\/$/, '');
    out.push({
      url: M160_WWW + '/kanmanhua/' + id + '/',
      title: titleM[1].trim(),
      thumbnailUrl: cover
    });
  }
  return out;
}

/** v2 解析 m 站分类页 #listbody li（a.ImgA 链接+图 / a.txtA 标题，.kt parseCategoryPage 同构） */
function parseListBody(html) {
  var out = [];
  var raw = String(html);
  var start = raw.indexOf('id="listbody"');
  if (start < 0) {
    return out;
  }
  var end = raw.indexOf('</ul>', start);
  var seg = end > start ? raw.substring(start, end) : raw.substring(start);
  var items = seg.split('<li>');
  for (var i = 1; i < items.length; i++) {
    var block = items[i];
    var hrefM = block.match(/href="(\/kanmanhua\/[A-Za-z0-9]+\/?)"/);
    var titleM = block.match(/class="txtA"\s*>([^<]*)</);
    if (!hrefM || !titleM || titleM[1].trim() === '') {
      continue;
    }
    var imgM = block.match(/<img\s+src="([^"]+)"/);
    var id = hrefM[1].replace(/^\/kanmanhua\//, '').replace(/\/$/, '');
    out.push({
      url: M160_WWW + '/kanmanhua/' + id + '/',
      title: titleM[1].trim(),
      thumbnailUrl: imgM ? imgM[1] : ''
    });
  }
  return out;
}

var source = {
  meta: function () {
    return { id: 200004, name: '漫画160', lang: 'zh', version: 2 };
  },

  /** v2 筛选器声明（对齐 .kt CategoryFilter：68 项扁平单选，全静态） */
  fetchFilterList: function () {
    var labels = ['连载中', '完结', '日韩', '内地', '港台', '欧美', '其他', '少年', '少女',
      '青年', '少儿', '热血', '格斗', '科幻', '竞技', '搞笑', '推理', '恐怖', '耽美', '恋爱',
      '生活', '战争', '故事', '冒险', '魔幻', '玄幻', '校园', '悬疑', '萌系', '穿越', '后宫',
      '都市', '武侠', '历史', '同人', '励志', '百合', '治愈', '机甲', '纯爱', '美食', '血腥',
      '僵尸', '恶搞', '虐心', '动作', '惊险', '唯美', '震撼', '复仇', '侦探', '脑洞', '奇幻',
      '宫斗', '爆笑', '运动', '青春', '灵异', '古风', '权谋', '节操', '明星', '暗黑', '社会',
      '浪漫', '仙侠', '伪娘'];
    var slugs = ['lianzai', 'wanjie', 'zaixian_rhmh', 'zaixian_dlmh', 'zaixian_gtmh',
      'zaixian_ommh', 'zaixian_qita', 'shaonianqu', 'shaonvqu', 'qingnian', 'shaoer',
      'rexue', 'gedou', 'kehuan', 'jingji', 'gaoxiao', 'tuili', 'kongbu', 'danmei',
      'lianai', 'shenghuo', 'zhanzheng', 'gushi', 'maoxian', 'mohuan', 'xuanhuan',
      'xiaoyuan', 'xuanyi', 'mengxi', 'chuanyue', 'hougong', 'dushi', 'wuxia', 'lishi',
      'tongren', 'lizhi', 'baihe', 'zhiyu', 'jijia', 'chunai', 'meishi', 'xuexing',
      'jiangshi', 'egao', 'nuexin', 'dongzuo', 'jingxian', 'weimei', 'zhenhan', 'fuchou',
      'zhentan', 'naodong', 'qihuan', 'gongdou', 'baoxiao', 'yundong', 'qingchun',
      'lingyi', 'gufeng', 'quanmou', 'jiecao', 'mingxing', 'anhei', 'shehui', 'langman',
      'xianxia', 'weiniang'];
    var options = [{ label: '全部分类', value: '' }];
    for (var i = 0; i < slugs.length; i++) {
      options.push({ label: labels[i], value: slugs[i] });
    }
    return Promise.resolve([
      { type: 'select', key: 'category', title: '分类', def: '', options: options }
    ]);
  },

  /** 防盗链关键：图片与页面请求同头（导入时被采集为图片请求头） */
  reqHeaders: function () {
    return {
      'User-Agent': UA,
      'Referer': M160_M + '/'
    };
  },

  /** GET + 退避重试（403/429/5xx/网络层，最多 3 次）；CF 挑战由宿主自动转 Web 通道 */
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
        if ((r.status === 403 || r.status === 429 || r.status >= 500) && attempt < 3) {
          attempt += 1;
          mochen.log('challenge/err ' + r.status + ' retry #' + attempt + ' ' + url);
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

  fetchPopularManga: function (page) {
    return this.http(M160_M + '/kanmanhua/zaixian_hit.html').then(function (r) {
      var out = parseItemBoxes(r.body);
      mochen.log('list ok: ' + out.length + ' 条');
      return { mangas: out, hasNextPage: false };
    });
  },

  fetchLatestUpdates: function (page) {
    return this.http(M160_M + '/kanmanhua/zaixian_recent.html').then(function (r) {
      var out = parseItemBoxes(r.body);
      mochen.log('list ok: ' + out.length + ' 条');
      return { mangas: out, hasNextPage: false };
    });
  },

  /** v2 搜索 + 筛选（对齐 .kt getSearchMangaList）：
   *  有关键词 → searchelxt1e1.aspx（原搜索不变）；
   *  空关键词 → m 站分类页 /kanmanhua/{slug}/（「全部分类」回落 zaixian_hit.html，
   *  .kt 同款），解析 #listbody 单页 */
  fetchSearchManga: function (page, query, filters) {
    var q = String(query || '').trim();
    if (q) {
      var url = M160_WWW + '/statics/searchelxt1e1.aspx?key=' +
        encodeURIComponent(q) + '&page=' + page;
      return this.http(url).then(function (r) {
        var out = parseItemBoxes(r.body);
        mochen.log('list ok: ' + out.length + ' 条' +
          (out.length > 0 && page < 50 ? '，有下一页' : '，末页'));
        return { mangas: out, hasNextPage: out.length > 0 && page < 50 };
      });
    }
    var f = filters || {};
    var path = f.category || 'zaixian_hit.html';
    var catUrl = M160_M + '/kanmanhua/' + path + (path.indexOf('.html') >= 0 ? '' : '/');
    return this.http(catUrl).then(function (r) {
      // 空分类回落 zaixian_hit.html 是 .itemBox 热榜页（parseItemBoxes），
      // slug 分类页才是 #listbody（parseListBody）
      var out = path.indexOf('.html') >= 0 ? parseItemBoxes(r.body) : parseListBody(r.body);
      mochen.log('category ok(' + path + '): ' + out.length + ' 条（单页）');
      return { mangas: out, hasNextPage: false };
    });
  },

  fetchMangaDetails: function (manga) {
    return this.http(manga.url).then(function (r) {
      var html = r.body;
      var out = {
        url: manga.url,
        title: manga.title,
        author: '',
        artist: '',
        description: '',
        genre: [],
        status: 0,
        thumbnailUrl: manga.thumbnailUrl || ''
      };
      var titleM = html.match(/class="mh-date-info-name"\s*>[\s\S]*?<h4>\s*<a[^>]*>([^<]+)<\/a>/);
      if (titleM) {
        out.title = titleM[1].trim();
      } else {
        var t2 = html.match(/class="txtItme h1"\s*>([^<]+)</);
        if (t2) {
          out.title = t2[1].trim();
        } else {
          var t3 = html.match(/<title>([^<]*)<\/title>/);
          if (t3) {
            out.title = t3[1].split('漫画')[0].trim();
          }
        }
      }
      var coverM = html.match(/class="mh-date-bgpic"\s*>[\s\S]*?<img\s+src="([^"]+)"/);
      if (coverM) {
        out.thumbnailUrl = coverM[1];
      } else {
        var c2 = html.match(/id="Cover"[\s\S]*?<img\s+src="([^"]+)"/);
        if (c2) {
          out.thumbnailUrl = c2[1];
        }
      }
      var authorM = html.match(/作者：\s*<em>([\s\S]*?)<\/em>/);
      if (authorM) {
        out.author = stripHtml(authorM[1]);
        out.artist = out.author;
      }
      var descM = html.match(/id="workint"[^>]*>\s*([\s\S]*?)\s*<\/div>/);
      if (descM) {
        out.description = stripHtml(descM[1]);
      }
      var statusM = html.match(/状态：\s*<em>([^<]+)<\/em>/);
      if (statusM) {
        var s = statusM[1].trim();
        if (s.indexOf('连载') >= 0) {
          out.status = 1;
        } else if (s.indexOf('完结') >= 0) {
          out.status = 2;
        }
      }
      mochen.log('detail ok: ' + out.title + ' / ' + out.author +
        ' / ' + (out.status === 2 ? '完结' : out.status === 1 ? '连载' : '未知'));
      return out;
    });
  },

  fetchChapterList: function (manga) {
    return this.http(manga.url).then(function (r) {
      var html = r.body;
      var out = [];
      var seen = {};
      var blocks = html.match(/id="(?:mh-chapter-list-ol|chapterList_ul)[^"]*"\s*>([\s\S]*?)<\/ul>/g) || [];
      for (var b = 0; b < blocks.length; b++) {
        var items = blocks[b].match(/<a\s+href="(\/kanmanhua\/\d+\/\d+\.html)"[^>]*>([\s\S]*?)<\/a>/g) || [];
        for (var i = 0; i < items.length; i++) {
          var m = items[i].match(/<a\s+href="(\/kanmanhua\/\d+\/\d+\.html)"[^>]*>([\s\S]*?)<\/a>/);
          if (!m || seen[m[1]]) {
            continue;
          }
          seen[m[1]] = true;
          var label = stripHtml(m[2]);
          var name = label === '' ? m[1] : label;
          out.push({
            url: M160_WWW + m[1],
            name: name,
            dateUpload: 0,
            chapterNumber: chapterNumberOf(name)
          });
        }
      }
      out.reverse();
      mochen.log('chapters ok: ' + out.length + ' 章' +
        (out.length ? '，第 1 章: ' + out[0].name : ''));
      return out;
    });
  },

  fetchPageList: function (chapter) {
    return this.http(chapter.url).then(function (r) {
      var html = r.body;
      var murlM = html.match(/qTcms_S_m_murl_e\s*=\s*"([^"]+)"/);
      if (!murlM) {
        throw new Error('找不到图片列表，页面结构可能已更改');
      }
      var decoded = b64ToUtf8(murlM[1]);
      if (decoded.indexOf('+http://') >= 0 || decoded.indexOf('+https://') >= 0) {
        throw new Error('该章节已下架');
      }
      var pidM = html.match(/qTcms_S_p_id\s*=\s*"(\d+)"/);
      var pid = pidM ? parseInt(pidM[1], 10) : 0;
      var cdn = pid > PID_THRESHOLD ? CDNS[pid % CDNS.length] : CDN_OLD;
      var out = [];
      var parts = decoded.split(PAGE_SEP);
      for (var i = 0; i < parts.length; i++) {
        var trimmed = parts[i].trim();
        if (trimmed === '') {
          continue;
        }
        var imageUrl = '';
        if (trimmed.indexOf('http://') === 0 || trimmed.indexOf('https://') === 0) {
          imageUrl = trimmed;
        } else if (trimmed.charAt(0) === '/') {
          imageUrl = cdn + encodePath(trimmed);
        } else {
          imageUrl = M160_WWW + '/statics/pic/?p=' + encodeURIComponent(trimmed);
        }
        out.push({ index: out.length, url: imageUrl, imageUrl: imageUrl });
      }
      mochen.log('pages ok: ' + out.length + ' 页（图片全量解析）');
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
