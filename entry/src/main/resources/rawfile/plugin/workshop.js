/**
 * 墨痕造源工坊沙箱脚本（v0.11）
 * 以独立沙箱会话（key '__workshop__'）运行在 JSRuntimeHub 隐藏 Web 中：
 *  - wsFetch(url, ua)：抓取列表页 → DOMParser → 扁平节点树
 *    （节点协议 i/p/d/t/id/cls/txt/attrs/nc，上限 3000 节点）
 *  - wsAnalyze(cIdx, tIdx, lIdx, covIdx)：容器兄弟重复组启发式扩展选择器
 *    + 容器内相对选择器推导（短→长候选链）+ 全容器提取预览
 * 本脚本不是图源插件（meta 仅占位）；仅供造源工坊页调用。
 * extractEntry 与 WorkshopSession.buildSkeleton 生成的骨架提取逻辑逐字一致
 * ——预览命中即安装所得。
 */

var DESKTOP_UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36';
var MAX_NODES = 3000;
var MAX_TXT = 80;
var SKIP_TAGS = { script: 1, style: 1, noscript: 1, template: 1, link: 1, meta: 1, br: 1 };

var wsDoc = null;
var wsRefs = [];
var wsDir = '';
var wsOrigin = '';

function parseHtml(html) {
  return new DOMParser().parseFromString(html, 'text/html');
}

function esc(s) {
  return (window.CSS && CSS.escape) ? CSS.escape(s) : String(s).replace(/([^\w-])/g, '\\$1');
}

function elText(el) {
  return el ? (el.textContent || '').replace(/\s+/g, ' ').trim() : '';
}

function dirOf(url) {
  var schemeEnd = url.indexOf('://') + 3;
  if (schemeEnd < 3) {
    return '';
  }
  var lastSlash = url.lastIndexOf('/');
  if (lastSlash < schemeEnd) {
    return url + '/';
  }
  return url.substring(0, lastSlash + 1);
}

function originOf(url) {
  var schemeEnd = url.indexOf('://') + 3;
  if (schemeEnd < 3) {
    return url;
  }
  var pathStart = url.indexOf('/', schemeEnd);
  return pathStart < 0 ? url : url.substring(0, pathStart);
}

function toAbs(href, dir, origin) {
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
  if (h.charAt(0) === '/') {
    return origin + h;
  }
  return dir + h;
}

function classesOf(el, cap) {
  var out = [];
  if (el.classList) {
    for (var i = 0; i < el.classList.length && i < cap; i++) {
      out.push(el.classList[i]);
    }
  }
  return out;
}

/** 元素签名：tag + 前 3 个 class（选择器生成基础） */
function sigOf(el) {
  var tag = (el.tagName || '').toLowerCase();
  var cls = classesOf(el, 3);
  if (!cls.length) {
    return tag;
  }
  var parts = [];
  for (var i = 0; i < cls.length; i++) {
    parts.push(esc(cls[i]));
  }
  return tag + '.' + parts.join('.');
}

function makeNode(el, idx, p, d) {
  var tag = (el.tagName || '').toLowerCase();
  var clsArr = classesOf(el, 4);
  var txt = '';
  for (var c = 0; c < el.childNodes.length; c++) {
    var cn = el.childNodes[c];
    if (cn.nodeType === 3) {
      txt += cn.nodeValue || '';
      if (txt.length > 200) {
        break;
      }
    }
  }
  txt = txt.replace(/\s+/g, ' ').trim().substring(0, MAX_TXT);
  var attrKeys = ['href', 'src', 'data-src', 'data-original', 'data-lazy-src', 'alt'];
  var attrs = [];
  for (var k = 0; k < attrKeys.length; k++) {
    var v = el.getAttribute ? (el.getAttribute(attrKeys[k]) || '') : '';
    if (v) {
      attrs.push(attrKeys[k] + '=' + v.substring(0, 120));
    }
  }
  return {
    i: idx,
    p: p,
    d: d,
    t: tag,
    id: el.id || '',
    cls: clsArr.join(' '),
    txt: txt,
    attrs: attrs.join(' | '),
    nc: el.children ? el.children.length : 0
  };
}

/** 先序遍历 DOM → 扁平节点数组 + 节点引用表（i → Element） */
function walk(root) {
  var nodes = [];
  wsRefs = [];
  function rec(el, p, d) {
    if (nodes.length >= MAX_NODES) {
      return;
    }
    var idx = nodes.length;
    nodes.push(makeNode(el, idx, p, d));
    wsRefs.push(el);
    var tag = (el.tagName || '').toLowerCase();
    if (tag === 'svg' || tag === 'canvas' || tag === 'video' || tag === 'audio') {
      return;
    }
    var kids = el.children || [];
    for (var i = 0; i < kids.length; i++) {
      var kt = (kids[i].tagName || '').toLowerCase();
      if (SKIP_TAGS[kt]) {
        continue;
      }
      rec(kids[i], idx, d + 1);
    }
  }
  rec(root, -1, 0);
  return nodes;
}

/** 祖先定位链：至多 4 级、遇文档内唯一 #id 截断锚定；通到 body 仍无锚点返回 null */
function pathOf(el) {
  var parts = [];
  var cur = el;
  var hops = 0;
  while (cur && cur !== wsDoc.body && hops < 4) {
    var idv = cur.id;
    if (idv && wsDoc.querySelectorAll('#' + esc(idv)).length === 1) {
      parts.unshift('#' + esc(idv));
      return parts.join(' ');
    }
    parts.unshift(sigOf(cur));
    cur = cur.parentElement;
    hops++;
  }
  return null;
}

function pickEl(root, sel) {
  if (!root || !sel) {
    return null;
  }
  try {
    return root.querySelector(sel);
  } catch (e) {
    return null;
  }
}

/** el 到 card 的选择器候选链（短→长）；el 不在 card 内返回 [] */
function relCandidates(card, el) {
  var chain = [];
  var cur = el;
  while (cur && cur !== card) {
    if (chain.length > 5) {
      return [];
    }
    chain.unshift(sigOf(cur));
    cur = cur.parentElement;
  }
  if (cur !== card) {
    return [];
  }
  var out = [];
  for (var start = chain.length - 1; start >= 0; start--) {
    out.push(chain.slice(start).join(' > '));
  }
  return out;
}

/** 卡片内相对选择器：候选链里第一个在示例卡片内命中的（最短优先） */
function bestRel(card, el) {
  var cands = relCandidates(card, el);
  for (var i = 0; i < cands.length; i++) {
    if (pickEl(card, cands[i])) {
      return cands[i];
    }
  }
  return '';
}

function attrOfImg(el) {
  if (!el || !el.getAttribute) {
    return '';
  }
  var keys = ['src', 'data-src', 'data-original', 'data-lazy-src'];
  for (var i = 0; i < keys.length; i++) {
    var v = el.getAttribute(keys[i]);
    if (v) {
      return v;
    }
  }
  return '';
}

/** 链接元素解析：a 直取 / 上溯 closest / 下探首个 a */
function resolveLink(el) {
  if (!el) {
    return '';
  }
  if ((el.tagName || '').toLowerCase() === 'a') {
    return el.getAttribute('href') || '';
  }
  var up = el.closest ? el.closest('a') : null;
  if (up) {
    return up.getAttribute('href') || '';
  }
  var inner = el.querySelector('a');
  return inner ? (inner.getAttribute('href') || '') : '';
}

/** 封面元素解析：img 直取 / 容器内下探 img / 容器自身懒加载属性 */
function resolveCover(el) {
  if (!el) {
    return '';
  }
  if ((el.tagName || '').toLowerCase() === 'img') {
    return attrOfImg(el);
  }
  var img = el.querySelector('img');
  if (img) {
    return attrOfImg(img);
  }
  return attrOfImg(el);
}

/** 单卡片提取（与生成的骨架插件逐字一致——预览即安装所得） */
function extractEntry(card, tSel, lSel, cSel) {
  var tEl = pickEl(card, tSel);
  var lEl = pickEl(card, lSel);
  var cEl = pickEl(card, cSel);
  return {
    title: tEl ? elText(tEl) : '',
    url: toAbs(resolveLink(lEl), wsDir, wsOrigin),
    cover: toAbs(resolveCover(cEl), wsDir, wsOrigin)
  };
}

var source = {
  meta: function () {
    return { id: '__workshop__', name: '造源工坊', lang: 'zh', version: 1 };
  },

  /** 抓取列表页 → 扁平节点树（供工坊页摊开点选） */
  wsFetch: function (url, ua) {
    var headers = {
      'User-Agent': ua || DESKTOP_UA,
      'Accept-Language': 'zh-CN,zh;q=0.9'
    };
    return mochen.http.get(url, headers).then(function (r) {
      if (r.status < 200 || r.status >= 400) {
        throw new Error('HTTP ' + r.status + '，站点可能拦截或地址有误');
      }
      wsDir = dirOf(url);
      wsOrigin = originOf(url);
      wsDoc = parseHtml(r.body);
      var root = wsDoc.body || wsDoc.documentElement;
      if (!root) {
        throw new Error('页面无内容');
      }
      var nodes = walk(root);
      mochen.log('wsFetch ok: ' + nodes.length + ' 节点 ' + url);
      return {
        title: (wsDoc.title || '').replace(/\s+/g, ' ').trim().substring(0, 60),
        count: nodes.length,
        nodes: nodes
      };
    });
  },

  /**
   * 点选结果分析 + 预览：
   *  - 容器：从示例卡片向上找最近祖先使其 ':scope > sig' 命中 >= 2（兄弟重复组），
   *    祖先可锚定则 'path > sig'，否则全局 sig 兜底；结果必须含示例卡片
   *  - 标题/链接/封面：卡片内相对选择器（候选链最短命中）
   *  - 全容器提取：统计 total / miss*，条目前 30 条返回
   */
  wsAnalyze: function (cIdx, tIdx, lIdx, covIdx) {
    if (!wsDoc) {
      throw new Error('请先抓取页面');
    }
    var card = wsRefs[cIdx];
    if (!card) {
      throw new Error('容器节点无效，请重新点选');
    }
    var sig = sigOf(card);
    var containerSel = sig;
    var anchor = card.parentElement;
    while (anchor && anchor !== wsDoc.documentElement) {
      var sibs = [];
      try {
        sibs = anchor.querySelectorAll(':scope > ' + sig);
      } catch (e) {
        sibs = [];
      }
      if (sibs.length >= 2) {
        var path = pathOf(anchor);
        if (path) {
          containerSel = path + ' > ' + sig;
        }
        break;
      }
      anchor = anchor.parentElement;
    }
    var cards = [];
    try {
      cards = wsDoc.querySelectorAll(containerSel);
    } catch (e) {
      cards = [];
    }
    var contains = false;
    for (var q = 0; q < cards.length; q++) {
      if (cards[q] === card) {
        contains = true;
        break;
      }
    }
    if (!contains) {
      containerSel = sig;
      try {
        cards = wsDoc.querySelectorAll(sig);
      } catch (e) {
        cards = [];
      }
    }
    var tSel = tIdx >= 0 && wsRefs[tIdx] ? bestRel(card, wsRefs[tIdx]) : '';
    var lSel = lIdx >= 0 && wsRefs[lIdx] ? bestRel(card, wsRefs[lIdx]) : '';
    var cSel = covIdx >= 0 && wsRefs[covIdx] ? bestRel(card, wsRefs[covIdx]) : '';
    var total = cards.length;
    var entries = [];
    var missT = 0;
    var missL = 0;
    var missC = 0;
    for (var i = 0; i < total; i++) {
      var ex = extractEntry(cards[i], tSel, lSel, cSel);
      if (!ex.title) {
        missT++;
      }
      if (!ex.url) {
        missL++;
      }
      if (!ex.cover) {
        missC++;
      }
      if (entries.length < 30) {
        entries.push(ex);
      }
    }
    mochen.log('wsAnalyze: sel=' + containerSel + ' total=' + total +
      ' missT=' + missT + ' missL=' + missL + ' missC=' + missC);
    return {
      containerSel: containerSel,
      titleSel: tSel,
      linkSel: lSel,
      coverSel: cSel,
      total: total,
      missTitle: missT,
      missLink: missL,
      missCover: missC,
      entries: entries
    };
  }
};
