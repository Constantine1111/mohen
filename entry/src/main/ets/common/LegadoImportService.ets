/**
 * 墨痕 Mohen - Legado 书源导入器（v0.14，声明式规则：CSS / XPath / JSONPath）
 * Legado 的 @js: / <js> / java: / {{}} 脚本规则与墨痕 DOMParser 沙箱不等价，
 * 本导入器只处理声明式选择器规则，转换为墨痕 JS 插件源码，
 * 走 PluginManager.importPlugin 正式导入链（沙箱校验 → 落盘 → 挂载）。
 * 不兼容的规则跳过并在结果中报告，不生成半成品。
 *
 * 支持的规则写法（字段值可为字符串、字符串数组或 A||B 候选）：
 * - @css:选择器@属性 / css:选择器@属性 / 选择器@属性（裸 CSS）
 * - @xpath:表达式 / xpath:表达式 / 以 // ./ / 开头的 XPath
 * - @json:表达式 / json:表达式 / 以 $. $[ 开头的 JSONPath
 * 属性 text / textNodes / html / outerHtml / href / src / a.href（子元素属性）。
 *
 * 生成的插件对每条规则独立求值：CSS 走 querySelector(All)，
 * XPath 走 document.evaluate，JSONPath 走内置精简求值器（$ . [] [*] ..）。
 * 规则类型可交叉组合（XPath 列表 + CSS 字段、JSON 列表 + XPath 字段等）。
 */
import { fileIo, picker } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { util } from '@kit.ArkTS';
import { PluginManager } from '../plugin/PluginManager';

const TAG: string = 'MohenLegado';

/** 导入结果（供 UI 汇总） */
export class LegadoImportResult {
  imported: number = 0;
  failed: number = 0;
  /** 被跳过的规则字段名 */
  skippedRules: string[] = [];
}

/** 单条声明式规则：t=css|xpath|json，e=表达式，a=CSS 属性 */
class SourceRule {
  t: string = '';
  e: string = '';
  a: string = '';

  constructor(t: string = '', e: string = '', a: string = '') {
    this.t = t;
    this.e = e;
    this.a = a;
  }

  static none(): SourceRule {
    return new SourceRule('', '', '');
  }

  isValid(): boolean {
    return this.e !== '';
  }
}

/** 生成插件时注入的配置（显式 class，字段全为 SourceRule/string） */
class LegadoConfig {
  host: string = '';
  searchUrl: string = '';
  sourceName: string = '';
  bookList: SourceRule = SourceRule.none();
  name: SourceRule = SourceRule.none();
  author: SourceRule = SourceRule.none();
  cover: SourceRule = SourceRule.none();
  bookUrl: SourceRule = SourceRule.none();
  chapterList: SourceRule = SourceRule.none();
  chapterName: SourceRule = SourceRule.none();
  chapterUrl: SourceRule = SourceRule.none();
  image: SourceRule = SourceRule.none();
}

export class LegadoImportService {
  /**
   * 选 .json（单个书源对象或数组）→ 逐个转换 → 导入。
   */
  static async importFromPicker(): Promise<LegadoImportResult> {
    const result: LegadoImportResult = new LegadoImportResult();
    const options: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
    options.maxSelectNumber = 1;
    options.fileSuffixFilters = ['.json'];
    const docPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker();
    const uris: string[] = await docPicker.select(options);
    if (uris.length === 0) {
      return result;
    }
    const content: string = LegadoImportService.readUri(uris[0]);
    const parsed: object = JSON.parse(content) as object;
    let sources: object[] = [];
    if (Array.isArray(parsed)) {
      sources = parsed as object[];
    } else {
      sources = [parsed];
    }
    for (const raw of sources) {
      try {
        const code: string | null = LegadoImportService.convert(raw, result);
        if (code === null) {
          result.failed++;
          continue;
        }
        const rec: Record<string, Object> = raw as Record<string, Object>;
        const nameRaw: Object | undefined = rec['bookSourceName'];
        const name: string = typeof nameRaw === 'string' && nameRaw !== ''
          ? nameRaw : 'Legado 源';
        await PluginManager.importPlugin(`legado_${LegadoImportService.safeFileName(name)}.js`, code);
        result.imported++;
      } catch (e) {
        result.failed++;
        hilog.warn(0x0000, TAG, `import one failed: ${(e as Error).message}`);
      }
    }
    return result;
  }

  /** 把一个 Legado 书源对象转成墨痕插件 JS；无 searchUrl 或无列表规则返回 null */
  private static convert(raw: object, result: LegadoImportResult): string | null {
    const rec: Record<string, Object> = raw as Record<string, Object>;
    const name: string = typeof rec['bookSourceName'] === 'string'
      ? rec['bookSourceName'] as string : 'Legado 源';
    const host: string = typeof rec['bookSourceUrl'] === 'string'
      ? rec['bookSourceUrl'] as string : '';
    const searchUrl: string = typeof rec['searchUrl'] === 'string'
      ? rec['searchUrl'] as string : '';
    if (host === '' || searchUrl === '') {
      hilog.warn(0x0000, TAG, `skip source without url/searchUrl: ${name}`);
      return null;
    }
    const ruleSearch: Record<string, Object> = LegadoImportService.objOf(rec['ruleSearch']);
    const ruleToc: Record<string, Object> = LegadoImportService.objOf(rec['ruleToc']);
    const ruleContent: Record<string, Object> = LegadoImportService.objOf(rec['ruleContent']);

    const bookList: SourceRule = LegadoImportService.rule(ruleSearch['bookList'], 'ruleSearch.bookList', result);
    if (!bookList.isValid()) {
      hilog.warn(0x0000, TAG, `skip source without declarative bookList: ${name}`);
      return null;
    }
    const rName: SourceRule = LegadoImportService.rule(ruleSearch['name'], 'ruleSearch.name', result);
    const rAuthor: SourceRule = LegadoImportService.rule(ruleSearch['author'], 'ruleSearch.author', result);
    const rCover: SourceRule = LegadoImportService.rule(ruleSearch['coverUrl'], 'ruleSearch.coverUrl', result);
    const rBookUrl: SourceRule = LegadoImportService.rule(ruleSearch['bookUrl'], 'ruleSearch.bookUrl', result);
    const chapList: SourceRule = LegadoImportService.rule(ruleToc['chapterList'], 'ruleToc.chapterList', result);
    const chapName: SourceRule = LegadoImportService.rule(ruleToc['chapterName'], 'ruleToc.chapterName', result);
    const chapUrl: SourceRule = LegadoImportService.rule(ruleToc['chapterUrl'], 'ruleToc.chapterUrl', result);
    const imgRule: SourceRule = LegadoImportService.rule(ruleContent['imageUrl'], 'ruleContent.imageUrl', result);

    const cfg: LegadoConfig = new LegadoConfig();
    cfg.host = host;
    cfg.searchUrl = searchUrl;
    cfg.sourceName = name;
    cfg.bookList = bookList;
    cfg.name = rName;
    cfg.author = rAuthor;
    cfg.cover = rCover;
    cfg.bookUrl = rBookUrl;
    cfg.chapterList = chapList;
    cfg.chapterName = chapName;
    cfg.chapterUrl = chapUrl;
    cfg.image = imgRule;
    return LegadoImportService.template(JSON.stringify(cfg));
  }

  /** 取规则：数组依次尝试，A||B 候选依次尝试，首个可解析者胜出 */
  private static rule(value: Object | undefined, field: string, result: LegadoImportResult): SourceRule {
    if (value === undefined || value === null) {
      return SourceRule.none();
    }
    if (Array.isArray(value)) {
      const arr: Object[] = value as Object[];
      for (const v of arr) {
        const r: SourceRule = LegadoImportService.ruleText(v, field, result);
        if (r.isValid()) {
          return r;
        }
      }
      return SourceRule.none();
    }
    return LegadoImportService.ruleText(value, field, result);
  }

  private static ruleText(value: Object, field: string, result: LegadoImportResult): SourceRule {
    let s: string = typeof value === 'string' ? value as string : '';
    s = s.trim();
    if (s === '') {
      return SourceRule.none();
    }
    if (s.indexOf('||') >= 0) {
      const parts: string[] = s.split('||');
      for (const p of parts) {
        const r: SourceRule = LegadoImportService.parseOne(p.trim());
        if (r.isValid()) {
          return r;
        }
      }
      result.skippedRules.push(`${field}: ${s.substring(0, 30)}`);
      return SourceRule.none();
    }
    const one: SourceRule = LegadoImportService.parseOne(s);
    if (!one.isValid()) {
      result.skippedRules.push(`${field}: ${s.substring(0, 30)}`);
    }
    return one;
  }

  /** 识别单条声明式规则；脚本/正则替换等不可安全转换的返回空 */
  private static parseOne(s: string): SourceRule {
    if (s.indexOf('@js:') === 0 || s.indexOf('<js>') === 0 || s.indexOf('{{') === 0 ||
      s.indexOf('java:') === 0 || s.indexOf('@java:') === 0 || s.indexOf('##') === 0) {
      return SourceRule.none();
    }
    // XPath
    if (s.indexOf('@xpath:') === 0 || s.indexOf('xpath:') === 0) {
      const e: string = s.substring(s.indexOf(':') + 1).trim();
      return e === '' ? SourceRule.none() : new SourceRule('xpath', e, '');
    }
    if (s.indexOf('//') === 0 || s.indexOf('./') === 0) {
      return new SourceRule('xpath', s, '');
    }
    if (s.charAt(0) === '/' && (s.indexOf('[') > 0 || s.lastIndexOf('/') > 0)) {
      return new SourceRule('xpath', s, '');
    }
    // CSS
    if (s.indexOf('@css:') === 0 || s.indexOf('css:') === 0) {
      const body: string = s.substring(s.indexOf(':') + 1);
      const at: number = body.lastIndexOf('@');
      const selector: string = (at > 0 ? body.substring(0, at) : body).trim();
      const attr: string = (at > 0 ? body.substring(at + 1) : 'text').trim();
      if (selector === '') {
        return SourceRule.none();
      }
      return new SourceRule('css', selector, attr === '' ? 'text' : attr);
    }
    // JSONPath
    if (s.indexOf('@json:') === 0 || s.indexOf('json:') === 0) {
      const e: string = s.substring(s.indexOf(':') + 1).trim();
      return e === '' ? SourceRule.none() : new SourceRule('json', e, '');
    }
    if (s.indexOf('$.') === 0 || s.indexOf('$[') === 0 || s === '$') {
      return new SourceRule('json', s, '');
    }
    // 裸 CSS（如 div.item@a.href）
    const bare: number = s.lastIndexOf('@');
    if (bare > 0) {
      const selector: string = s.substring(0, bare).trim();
      const attr: string = s.substring(bare + 1).trim();
      if (selector !== '') {
        return new SourceRule('css', selector, attr === '' ? 'text' : attr);
      }
    }
    return SourceRule.none();
  }

  /**
   * 插件模板：规则执行器（CSS / XPath / JSONPath）+ 九方法契约。
   * 所有规则以 JSON 字面量内插，运行时按 t 分派求值。
   */
  private static template(cfgJson: string): string {
    return `/**
 * Legado 导入源（墨痕自动转换：CSS / XPath / JSONPath 声明式规则）
 * 由「导入 Legado 源」生成；@js / java / {{}} 等脚本规则未转换。
 */
var CFG = ${cfgJson};

function parse(html) { return new DOMParser().parseFromString(String(html), 'text/html'); }
function abs(href) {
  if (!href) return '';
  var h = String(href).trim();
  if (h.indexOf('http://') === 0 || h.indexOf('https://') === 0) return h;
  if (h.indexOf('//') === 0) return 'https:' + h;
  if (h.indexOf('data:') === 0 || h.indexOf('blob:') === 0) return h;
  return CFG.host.replace(/\\/+$/, '') + (h.charAt(0) === '/' ? h : '/' + h);
}
function fill(tpl, key, page) {
  return String(tpl).replace(/\\{\\{key\\}\\}/g, encodeURIComponent(key || ''))
    .replace(/\\{\\{page\\}\\}/g, String(page || 1));
}
function get(url) {
  return mochen.http.get(url, { 'User-Agent': 'Mozilla/5.0' }).then(function (r) { return r.body; });
}
function jsonOf(html) {
  try { return JSON.parse(String(html)); } catch (e) { return null; }
}
function nodeText(n) {
  if (n === null || n === undefined) return '';
  if (typeof n === 'string' || typeof n === 'number' || typeof n === 'boolean') return String(n);
  if (n.nodeType === 2 || n.nodeType === 3) return String(n.nodeValue || '').trim();
  if (n.textContent !== undefined) return String(n.textContent || '').replace(/\\s+/g, ' ').trim();
  return '';
}

/* 精简 JSONPath：$ .key [key] ['key'] [n] [*] ..key */
function jpTokens(expr) {
  var s = String(expr || '').trim();
  var toks = [];
  var i = 0;
  if (s.charAt(0) === '$') i = 1;
  while (i < s.length && toks.length < 64) {
    var c = s.charAt(i);
    if (c === '.') {
      var rec = false;
      if (s.charAt(i + 1) === '.') { rec = true; i += 2; } else { i += 1; }
      var st = i;
      while (i < s.length && /[A-Za-z0-9_$-]/.test(s.charAt(i))) i++;
      var name = s.substring(st, i);
      if (name !== '') toks.push({ k: rec ? 'rec' : 'field', name: name });
    } else if (c === '[') {
      var end = s.indexOf(']', i + 1);
      if (end < 0) break;
      var inner = s.substring(i + 1, end).trim();
      i = end + 1;
      if (inner === '*') {
        toks.push({ k: 'wild' });
      } else if ((inner.charAt(0) === '"' && inner.charAt(inner.length - 1) === '"') ||
                 (inner.charAt(0) === "'" && inner.charAt(inner.length - 1) === "'")) {
        toks.push({ k: 'field', name: inner.substring(1, inner.length - 1) });
      } else if (/^-?\\d+$/.test(inner)) {
        toks.push({ k: 'index', index: parseInt(inner, 10) });
      } else if (inner !== '') {
        toks.push({ k: 'field', name: inner });
      }
    } else if (c === '*') {
      toks.push({ k: 'wild' }); i++;
    } else {
      i++;
    }
  }
  return toks;
}
function jpChildren(val, tok) {
  var out = [];
  if (val === null || val === undefined) return out;
  if (tok.k === 'field') {
    if (Array.isArray(val)) {
      for (var i = 0; i < val.length; i++) {
        if (val[i] !== null && typeof val[i] === 'object' && val[i][tok.name] !== undefined) out.push(val[i][tok.name]);
      }
    } else if (typeof val === 'object' && val[tok.name] !== undefined) {
      out.push(val[tok.name]);
    }
  } else if (tok.k === 'index') {
    if (Array.isArray(val) && val[tok.index] !== undefined) out.push(val[tok.index]);
  } else if (tok.k === 'wild') {
    if (Array.isArray(val)) out = out.concat(val);
    else if (typeof val === 'object') { for (var k in val) out.push(val[k]); }
  } else if (tok.k === 'rec') {
    function walk(v, depth) {
      if (depth > 32 || v === null || v === undefined || typeof v !== 'object') return;
      if (v[tok.name] !== undefined) out.push(v[tok.name]);
      if (Array.isArray(v)) { for (var a = 0; a < v.length; a++) walk(v[a], depth + 1); }
      else { for (var b in v) walk(v[b], depth + 1); }
    }
    walk(val, 0);
  }
  return out;
}
function jpQuery(root, expr) {
  var toks = jpTokens(expr);
  var cur = [root];
  for (var t = 0; t < toks.length; t++) {
    var next = [];
    for (var i = 0; i < cur.length; i++) {
      var cs = jpChildren(cur[i], toks[t]);
      for (var j = 0; j < cs.length; j++) next.push(cs[j]);
    }
    cur = next;
    if (cur.length === 0) break;
  }
  return cur;
}
function jpFirst(root, expr) {
  var all = jpQuery(root, expr);
  if (all.length === 0) return '';
  var v = all[0];
  if (v === null || v === undefined || typeof v === 'object') return '';
  return String(v);
}

function attrOf(node, attr, def) {
  if (node === null || node === undefined) return def || '';
  if (!attr || attr === 'text' || attr === 'textNodes' || attr === 'all') {
    return nodeText(node) || (def || '');
  }
  if (attr === 'html' || attr === 'innerHTML') return (node.innerHTML || '') || (def || '');
  if (attr === 'outerHtml') return (node.outerHTML || '') || (def || '');
  var sub = null;
  var key = attr;
  var m = /^([A-Za-z0-9_.#\\[\\]()*>+~,\\s-]+)[@.]([A-Za-z_:][\\w:.-]*)$/.exec(attr);
  if (m) { sub = m[1]; key = m[2]; }
  var target = node;
  if (sub && node.querySelector) target = node.querySelector(sub);
  if (!target || !target.getAttribute) return def || '';
  var v = target.getAttribute(key);
  return v === null ? (def || '') : v;
}
function xpathNodes(doc, context, expr) {
  var out = [];
  try {
    var r = doc.evaluate(expr, context || doc, null, 0, null);
    if (r.snapshotLength !== undefined) {
      for (var i = 0; i < r.snapshotLength; i++) out.push(r.snapshotItem(i));
    } else if (r.iterateNext) {
      var n;
      var guard = 0;
      while ((n = r.iterateNext()) !== null && guard++ < 1000) out.push(n);
    } else if (r.singleNodeValue) {
      out.push(r.singleNodeValue);
    }
  } catch (e) {
  }
  return out;
}
function xpathOne(doc, context, expr, def) {
  try {
    var r = doc.evaluate(expr, context || doc, null, 0, null);
    if (r.resultType === 1 || r.resultType === 2 || r.resultType === 3) {
      var s = String(r.stringValue === undefined ? r.numberValue : r.stringValue);
      return s === '' ? (def || '') : s;
    }
    var n = null;
    if (r.singleNodeValue !== undefined && r.singleNodeValue !== null) n = r.singleNodeValue;
    else if (r.snapshotLength > 0) n = r.snapshotItem(0);
    else if (r.iterateNext) n = r.iterateNext();
    var v = nodeText(n);
    return v === '' ? (def || '') : v;
  } catch (e) {
    var m = /^(.*)@([A-Za-z_:][\\w:.-]*)$/.exec(expr);
    if (m && m[1].trim() !== '') {
      try {
        var r2 = doc.evaluate(m[1].trim(), context || doc, null, 9, null);
        var n2 = r2.singleNodeValue;
        if (n2 && n2.getAttribute) return n2.getAttribute(m[2]) || (def || '');
      } catch (e2) {
      }
    }
    return def || '';
  }
}
function selectList(html, rule, ref) {
  if (!rule || !rule.e) return [];
  if (rule.t === 'json') {
    var data = (ref && ref.json !== undefined) ? ref.json : jsonOf(html);
    if (data === null || data === undefined) return [];
    var vals = jpQuery(data, rule.e);
    if (vals.length === 1 && Array.isArray(vals[0])) vals = vals[0];
    return vals;
  }
  var doc = (ref && ref.doc) ? ref.doc : parse(html);
  if (ref) ref.doc = doc;
  if (rule.t === 'xpath') return xpathNodes(doc, doc, rule.e);
  var nodes = doc.querySelectorAll(rule.e || 'body');
  var out = [];
  for (var i = 0; i < nodes.length; i++) out.push(nodes[i]);
  return out;
}
function pickVal(item, rule, def, ref) {
  if (!rule || !rule.e) return def || '';
  if (rule.t === 'json') {
    var data = item;
    if (data && data.nodeType !== undefined) {
      data = (ref && ref.json !== undefined) ? ref.json : jsonOf(nodeText(item));
    } else if (typeof data === 'string') {
      data = jsonOf(data);
    }
    return jpFirst(data, rule.e) || (def || '');
  }
  var doc = (ref && ref.doc) ? ref.doc : parse(ref ? ref.html : '');
  if (ref) ref.doc = doc;
  var ctx = (item && item.nodeType) ? item : doc;
  if (rule.t === 'xpath') return xpathOne(doc, ctx, rule.e, def);
  var node = null;
  if (item && item.querySelector) node = rule.e ? item.querySelector(rule.e) : item;
  else if (doc && rule.e) node = doc.querySelector(rule.e);
  return attrOf(node, rule.a, def);
}
function itemHref(it) {
  if (!it) return '';
  if (it.getAttribute) return it.getAttribute('href') || '';
  if (typeof it === 'object') return it.url || it.bookUrl || it.chapterUrl || '';
  return '';
}
function listFrom(html, ref) {
  var items = selectList(html, CFG.bookList, ref);
  var out = [];
  for (var i = 0; i < items.length && out.length < 200; i++) {
    var it = items[i];
    var url = abs(pickVal(it, CFG.bookUrl, itemHref(it), ref));
    var title = pickVal(it, CFG.name, '', ref);
    if (!url || !title) continue;
    out.push({ url: url, title: title, thumbnailUrl: abs(pickVal(it, CFG.cover, '', ref)) });
  }
  return { mangas: out, hasNextPage: false };
}
function detailFrom(html, manga, ref) {
  var root = (ref.json !== null && ref.json !== undefined) ? ref.json : parse(html);
  return {
    url: manga.url,
    title: pickVal(root, CFG.name, manga.title, ref),
    author: pickVal(root, CFG.author, '', ref),
    artist: '',
    description: '',
    genre: [],
    status: 0,
    thumbnailUrl: abs(pickVal(root, CFG.cover, manga.thumbnailUrl, ref))
  };
}
function chaptersFrom(html, ref) {
  var items = selectList(html, CFG.chapterList, ref);
  var out = [];
  for (var i = 0; i < items.length && out.length < 3000; i++) {
    var it = items[i];
    var url = abs(pickVal(it, CFG.chapterUrl, itemHref(it), ref));
    if (!url) continue;
    var name = pickVal(it, CFG.chapterName, '第 ' + (i + 1) + ' 话', ref);
    out.push({ url: url, name: name, dateUpload: 0, chapterNumber: i + 1 });
  }
  return out;
}

var source = {
  meta: function () {
    return { id: '', name: CFG.sourceName, lang: 'zh', version: 1 };
  },
  fetchPopularManga: function (page) {
    return get(fill(CFG.searchUrl, '', page)).then(function (html) {
      return listFrom(html, { html: html, json: jsonOf(html), doc: null });
    });
  },
  fetchLatestUpdates: function (page) {
    return get(fill(CFG.searchUrl, '', page)).then(function (h) {
      return listFrom(h, { html: h, json: jsonOf(h), doc: null });
    });
  },
  fetchSearchManga: function (page, query) {
    return get(fill(CFG.searchUrl, query, page)).then(function (h) {
      return listFrom(h, { html: h, json: jsonOf(h), doc: null });
    });
  },
  fetchMangaDetails: function (manga) {
    return get(manga.url).then(function (html) {
      return detailFrom(html, manga, { html: html, json: jsonOf(html), doc: null });
    });
  },
  fetchChapterList: function (manga) {
    if (!CFG.chapterList || !CFG.chapterList.e) return Promise.resolve([]);
    return get(manga.url).then(function (html) {
      return chaptersFrom(html, { html: html, json: jsonOf(html), doc: null });
    });
  },
  fetchPageList: function (chapter) {
    return get(chapter.url).then(function (html) {
      var ref = { html: html, json: jsonOf(html), doc: null };
      var rule = (CFG.image && CFG.image.e) ? CFG.image : { t: 'css', e: 'img', a: 'src' };
      var nodes = selectList(html, rule, ref);
      var out = [];
      for (var i = 0; i < nodes.length; i++) {
        var n = nodes[i];
        var src = '';
        if (typeof n === 'string' || typeof n === 'number') {
          src = String(n);
        } else if (n && n.nodeType) {
          src = attrOf(n, 'src', '');
          if (!src) src = nodeText(n);
        } else if (n && typeof n === 'object') {
          src = n.url || n.src || n.image || '';
        }
        src = abs(src);
        if (src) out.push({ index: out.length, url: chapter.url, imageUrl: src });
      }
      if (out.length === 0) throw new Error('正文未发现图片');
      return out;
    });
  },
  fetchPageImage: function (chapter, page) {
    return Promise.resolve({ imageUrl: page.imageUrl || '' });
  }
};
`;
  }

  private static objOf(value: Object | undefined): Record<string, Object> {
    if (value !== null && value !== undefined && typeof value === 'object' && !Array.isArray(value)) {
      return value as Record<string, Object>;
    }
    const empty: Record<string, Object> = {};
    return empty;
  }

  private static readUri(uri: string): string {
    const decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
    const f: fileIo.File = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
    try {
      const stat: fileIo.Stat = fileIo.statSync(f.fd);
      const buf: ArrayBuffer = new ArrayBuffer(stat.size);
      fileIo.readSync(f.fd, buf);
      return decoder.decodeToString(new Uint8Array(buf));
    } finally {
      try {
        fileIo.closeSync(f);
      } catch (e) {
        // 关闭失败不掩盖读取结果
      }
    }
  }

  private static safeFileName(name: string): string {
    return name.replace(/[\\/:*?"<>|\s]/g, '_').substring(0, 40);
  }
}
