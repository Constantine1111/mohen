/**
 * 墨痕 Mohen - Legado 书源导入器（v0.13，CSS 选择器子集）
 * Legado 规则语法（XPath / JSONPath / @js: 脚本）与墨痕 DOMParser 沙箱不等价，
 * 本导入器只处理「@css:选择器@属性」声明式规则，转换为墨痕 JS 插件源码，
 * 走 PluginManager.importPlugin 正式导入链（沙箱校验 → 落盘 → 挂载）。
 * 不兼容的规则（xpath:/json:/@js:/java:）跳过并在结果中报告，不生成半成品。
 *
 * 支持字段：
 * - searchUrl：搜索地址模板（{{key}} 关键词、{{page}} 页码）
 * - ruleSearch：bookList / name / author / coverUrl / bookUrl
 * - ruleToc：chapterList / chapterName / chapterUrl
 * - ruleContent：content（取 HTML 抽 img）/ imageUrl
 * 无 ruleToc/ruleContent 的源仍能导入（章节/正文返回提示）。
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
  /** 被跳过的规则字段名（如 ruleToc.chapterList=xpath:...） */
  skippedRules: string[] = [];
}

/** 单条 @css 规则解析结果（class 以满足 ArkTS 显式类型约束） */
class CssRule {
  selector: string = '';
  attr: string = 'text';

  constructor(selector: string = '', attr: string = 'text') {
    this.selector = selector;
    this.attr = attr;
  }
}

/** 生成插件时注入的配置（显式 class，字段全为 CssRule/string） */
class LegadoConfig {
  host: string = '';
  searchUrl: string = '';
  sourceName: string = '';
  bookList: CssRule = new CssRule();
  name: CssRule = new CssRule();
  author: CssRule = new CssRule();
  cover: CssRule = new CssRule();
  bookUrl: CssRule = new CssRule();
  chapterList: CssRule = new CssRule();
  chapterName: CssRule = new CssRule();
  chapterUrl: CssRule = new CssRule();
  image: CssRule = new CssRule();
}

/** Legado 原始规则对象（字段值可能是字符串或字符串数组） */
type RuleValue = string | string[];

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

  /** 把一个 Legado 书源对象转成墨痕插件 JS；无可用 searchUrl 返回 null */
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

    const bookList: CssRule | null = LegadoImportService.rule(ruleSearch['bookList'], 'ruleSearch.bookList', result);
    const rName: CssRule | null = LegadoImportService.rule(ruleSearch['name'], 'ruleSearch.name', result);
    const rAuthor: CssRule | null = LegadoImportService.rule(ruleSearch['author'], 'ruleSearch.author', result);
    const rCover: CssRule | null = LegadoImportService.rule(ruleSearch['coverUrl'], 'ruleSearch.coverUrl', result);
    const rBookUrl: CssRule | null = LegadoImportService.rule(ruleSearch['bookUrl'], 'ruleSearch.bookUrl', result);
    const chapList: CssRule | null = LegadoImportService.rule(ruleToc['chapterList'], 'ruleToc.chapterList', result);
    const chapName: CssRule | null = LegadoImportService.rule(ruleToc['chapterName'], 'ruleToc.chapterName', result);
    const chapUrl: CssRule | null = LegadoImportService.rule(ruleToc['chapterUrl'], 'ruleToc.chapterUrl', result);
    const imgRule: CssRule | null = LegadoImportService.rule(ruleContent['imageUrl'], 'ruleContent.imageUrl', result);

    if (bookList === null || rBookUrl === null) {
      hilog.warn(0x0000, TAG, `skip source without css list/url rule: ${name}`);
      return null;
    }

    /** 生成插件源码：所有规则以 JSON 字面量内插，运行时用 DOMParser + querySelectorAll 执行 */
    const cfg: LegadoConfig = new LegadoConfig();
    cfg.host = host;
    cfg.searchUrl = searchUrl;
    cfg.sourceName = name;
    cfg.bookList = bookList;
    cfg.name = rName ?? new CssRule();
    cfg.author = rAuthor ?? new CssRule();
    cfg.cover = rCover ?? new CssRule();
    cfg.bookUrl = rBookUrl;
    cfg.chapterList = chapList ?? new CssRule();
    cfg.chapterName = chapName ?? new CssRule();
    cfg.chapterUrl = chapUrl ?? new CssRule();
    cfg.image = imgRule ?? new CssRule();
    const cfgJson: string = JSON.stringify(cfg);
    return LegadoImportService.template(cfgJson);
  }

  /** 插件模板：通用 CSS 规则执行器 + 九方法契约 */
  private static template(cfgJson: string): string {
    return `/**
 * Legado 导入源（墨痕 CSS 子集自动转换）
 * 由「导入 Legado 源」生成；仅含 @css 声明式规则，不支持 xpath/js 规则。
 */
var CFG = ${cfgJson};

function parse(html) { return new DOMParser().parseFromString(html, 'text/html'); }
function abs(href) {
  if (!href) return '';
  var h = String(href).trim();
  if (h.indexOf('http://') === 0 || h.indexOf('https://') === 0) return h;
  if (h.indexOf('//') === 0) return 'https:' + h;
  return CFG.host.replace(/\\/+$/, '') + (h.charAt(0) === '/' ? h : '/' + h);
}
function pick(el, rule) {
  if (!el || !rule) return '';
  var node = rule.selector ? el.querySelector(rule.selector) : el;
  if (!node) return '';
  var attr = rule.attr || 'text';
  if (attr === 'text') return (node.textContent || '').replace(/\\s+/g, ' ').trim();
  if (attr === 'html') return node.innerHTML || '';
  return node.getAttribute(attr) || '';
}
function applyRule(text, rule, def) {
  var v = pick(parse(text), rule);
  return v === '' ? (def || '') : v;
}
function fill(tpl, key, page) {
  return String(tpl).replace(/\\{\\{key\\}\\}/g, encodeURIComponent(key || ''))
    .replace(/\\{\\{page\\}\\}/g, String(page || 1));
}
function get(url) {
  return mochen.http.get(url, { 'User-Agent': 'Mozilla/5.0' }).then(function (r) { return r.body; });
}
function listFrom(html, page) {
  var doc = parse(html);
  var nodes = doc.querySelectorAll(CFG.bookList.selector || 'body');
  var out = [];
  for (var i = 0; i < nodes.length; i++) {
    var n = nodes[i];
    var url = abs(CFG.bookUrl.selector ? pick(n, CFG.bookUrl) : (n.getAttribute('href') || ''));
    var title = applyRule(n.outerHTML, CFG.name, '');
    if (!url || !title) continue;
    out.push({ url: url, title: title,
      thumbnailUrl: abs(applyRule(n.outerHTML, CFG.cover, '')) });
  }
  return { mangas: out, hasNextPage: false };
}

var source = {
  meta: function () {
    return { id: '', name: CFG.sourceName, lang: 'zh', version: 1 };
  },
  fetchPopularManga: function (page) {
    return get(fill(CFG.searchUrl, '', page)).then(function (h) { return listFrom(h, page); });
  },
  fetchLatestUpdates: function (page) {
    return get(fill(CFG.searchUrl, '', page)).then(function (h) { return listFrom(h, page); });
  },
  fetchSearchManga: function (page, query) {
    return get(fill(CFG.searchUrl, query, page)).then(function (h) { return listFrom(h, page); });
  },
  fetchMangaDetails: function (manga) {
    return get(manga.url).then(function (html) {
      var out = { url: manga.url, title: applyRule(html, CFG.name, manga.title),
        author: applyRule(html, CFG.author, ''), artist: '',
        description: '', genre: [], status: 0,
        thumbnailUrl: applyRule(html, CFG.cover, manga.thumbnailUrl) };
      return out;
    });
  },
  fetchChapterList: function (manga) {
    if (!CFG.chapterList) return Promise.resolve([]);
    return get(manga.url).then(function (html) {
      var doc = parse(html);
      var nodes = doc.querySelectorAll(CFG.chapterList.selector || 'body');
      var out = [];
      for (var i = 0; i < nodes.length; i++) {
        var n = nodes[i];
        var name = applyRule(n.outerHTML, CFG.chapterName, '第 ' + (i + 1) + ' 话');
        var url = abs(CFG.chapterUrl.selector ? pick(n, CFG.chapterUrl) : (n.getAttribute('href') || ''));
        if (!url) continue;
        out.push({ url: url, name: name, dateUpload: 0, chapterNumber: i + 1 });
      }
      return out;
    });
  },
  fetchPageList: function (chapter) {
    return get(chapter.url).then(function (html) {
      var doc = parse(html);
      var nodes;
      if (CFG.image && CFG.image.selector) {
        nodes = doc.querySelectorAll(CFG.image.selector);
      } else {
        nodes = doc.querySelectorAll('img');
      }
      var out = [];
      for (var i = 0; i < nodes.length; i++) {
        var src = nodes[i].getAttribute('src') || nodes[i].getAttribute('data-src') || '';
        if (src) out.push({ index: out.length, url: chapter.url, imageUrl: abs(src) });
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

  /** 解析规则值：只接受 @css: 开头；其余记录跳过并返回 null */
  private static rule(value: Object | undefined, field: string,
    result: LegadoImportResult): CssRule | null {
    let raw: string = '';
    if (typeof value === 'string') {
      raw = value as string;
    } else if (Array.isArray(value) && value.length > 0 && typeof value[0] === 'string') {
      raw = value[0] as string;
    }
    if (raw === '') {
      return null;
    }
    const trimmed: string = raw.trim();
    if (trimmed.indexOf('@css:') !== 0) {
      result.skippedRules.push(`${field}: ${trimmed.substring(0, 30)}`);
      return null;
    }
    const body: string = trimmed.substring(5);
    const at: number = body.lastIndexOf('@');
    const selector: string = at > 0 ? body.substring(0, at) : body;
    const attr: string = at > 0 ? body.substring(at + 1) : 'text';
    if (selector === '') {
      return null;
    }
    return new CssRule(selector, attr);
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
