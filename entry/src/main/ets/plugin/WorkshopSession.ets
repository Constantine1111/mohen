/**
 * 墨痕 Mohen - 造源工坊会话与骨架生成（v0.11）
 * 工坊沙箱脚本（rawfile plugin/workshop.js）以独立 key '__workshop__' 复用
 * JSRuntimeHub 装载/invoke 通道（工坊会话不进插件注册表，meta 仅占位）。
 * buildSkeleton 产出的骨架插件经 PluginManager.importPlugin 走正式导入链
 * （沙箱试装校验 → id 水位 → 落盘 → 挂载）；骨架提取逻辑与 workshop.js
 * 的 extractEntry 逐字一致——预览命中即安装所得。
 */

import { util } from '@kit.ArkTS';
import { common } from '@kit.AbilityKit';
import { JSRuntimeHub } from './JSRuntimeHub';

const WORKSHOP_KEY: string = '__workshop__';
const WORKSHOP_FILE: string = 'plugin/workshop.js';
/** 默认桌面 UA（与 PluginManager 默认图片请求头一致） */
export const WORKSHOP_DEFAULT_UA: string =
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36';

/** DOM 树节点（workshop.js wsFetch 节点协议） */
export class WsNode {
  i: number = 0;
  /** 父节点下标（根为 -1） */
  p: number = -1;
  /** 深度（body 为 0） */
  d: number = 0;
  t: string = '';
  id: string = '';
  cls: string = '';
  txt: string = '';
  attrs: string = '';
  /** 子元素数量 */
  nc: number = 0;
}

/** wsFetch 结果 */
export class WsFetchResult {
  title: string = '';
  count: number = 0;
  nodes: WsNode[] = [];
}

/** 预览条目 */
export class WsEntry {
  title: string = '';
  url: string = '';
  cover: string = '';
}

/** wsAnalyze 结果（四选择器 + 全容器提取统计） */
export class WsAnalyzeResult {
  containerSel: string = '';
  titleSel: string = '';
  linkSel: string = '';
  coverSel: string = '';
  total: number = 0;
  missTitle: number = 0;
  missLink: number = 0;
  missCover: number = 0;
  entries: WsEntry[] = [];
}

function wsStr(rec: Record<string, Object>, key: string): string {
  const v: Object | undefined = rec[key];
  return typeof v === 'string' ? v : '';
}

function wsNum(rec: Record<string, Object>, key: string): number {
  const v: Object | undefined = rec[key];
  return typeof v === 'number' ? v : 0;
}

export class WorkshopSession {
  private static loaded: boolean = false;

  /** 装载工坊沙箱脚本（幂等；页面每次进入调用） */
  public static async ensureLoaded(ctx: common.Context): Promise<void> {
    if (WorkshopSession.loaded) {
      return;
    }
    let raw: Uint8Array;
    try {
      raw = await ctx.resourceManager.getRawFileContent(WORKSHOP_FILE);
    } catch (e) {
      throw new Error('工坊脚本读取失败');
    }
    const code: string = util.TextDecoder.create('utf-8').decodeToString(raw);
    await JSRuntimeHub.loadPlugin(WORKSHOP_KEY, code);
    WorkshopSession.loaded = true;
  }

  /** 抓取列表页 → 扁平节点树 */
  public static async fetch(ctx: common.Context, url: string, ua: string): Promise<WsFetchResult> {
    await WorkshopSession.ensureLoaded(ctx);
    const rawJson: string = await JSRuntimeHub.invoke(WORKSHOP_KEY, 'wsFetch', [url, ua]);
    const rec: Record<string, Object> = JSON.parse(rawJson) as Record<string, Object>;
    const out: WsFetchResult = new WsFetchResult();
    out.title = wsStr(rec, 'title');
    out.count = wsNum(rec, 'count');
    const rawNodes: Object | undefined = rec['nodes'];
    if (Array.isArray(rawNodes)) {
      const arr: object[] = rawNodes as object[];
      for (const item of arr) {
        const n: Record<string, Object> = item as Record<string, Object>;
        const node: WsNode = new WsNode();
        node.i = wsNum(n, 'i');
        node.p = wsNum(n, 'p');
        node.d = wsNum(n, 'd');
        node.t = wsStr(n, 't');
        node.id = wsStr(n, 'id');
        node.cls = wsStr(n, 'cls');
        node.txt = wsStr(n, 'txt');
        node.attrs = wsStr(n, 'attrs');
        node.nc = wsNum(n, 'nc');
        out.nodes.push(node);
      }
    }
    return out;
  }

  /** 点选结果分析 + 命中预览 */
  public static async analyze(ctx: common.Context, containerIdx: number, titleIdx: number,
    linkIdx: number, coverIdx: number): Promise<WsAnalyzeResult> {
    await WorkshopSession.ensureLoaded(ctx);
    const rawJson: string = await JSRuntimeHub.invoke(WORKSHOP_KEY, 'wsAnalyze',
      [containerIdx, titleIdx, linkIdx, coverIdx]);
    const rec: Record<string, Object> = JSON.parse(rawJson) as Record<string, Object>;
    const out: WsAnalyzeResult = new WsAnalyzeResult();
    out.containerSel = wsStr(rec, 'containerSel');
    out.titleSel = wsStr(rec, 'titleSel');
    out.linkSel = wsStr(rec, 'linkSel');
    out.coverSel = wsStr(rec, 'coverSel');
    out.total = wsNum(rec, 'total');
    out.missTitle = wsNum(rec, 'missTitle');
    out.missLink = wsNum(rec, 'missLink');
    out.missCover = wsNum(rec, 'missCover');
    const rawEntries: Object | undefined = rec['entries'];
    if (Array.isArray(rawEntries)) {
      const arr: object[] = rawEntries as object[];
      for (const item of arr) {
        const e: Record<string, Object> = item as Record<string, Object>;
        const entry: WsEntry = new WsEntry();
        entry.title = wsStr(e, 'title');
        entry.url = wsStr(e, 'url');
        entry.cover = wsStr(e, 'cover');
        out.entries.push(entry);
      }
    }
    return out;
  }

  private static originOf(url: string): string {
    const schemeEnd: number = url.indexOf('://') + 3;
    if (schemeEnd < 3) {
      return url;
    }
    const pathStart: number = url.indexOf('/', schemeEnd);
    return pathStart < 0 ? url : url.substring(0, pathStart);
  }

  private static dirOf(url: string): string {
    const schemeEnd: number = url.indexOf('://') + 3;
    if (schemeEnd < 3) {
      return '';
    }
    const lastSlash: number = url.lastIndexOf('/');
    if (lastSlash < schemeEnd) {
      return `${url}/`;
    }
    return url.substring(0, lastSlash + 1);
  }

  /**
   * 生成插件骨架：列表解析（热门/最新/搜索共用抓取页）即刻可用，
   * 详情/章节/页面/翻页留 TODO stub。提取逻辑与 workshop.js extractEntry 一致。
   */
  public static buildSkeleton(name: string, url: string, ua: string,
    containerSel: string, titleSel: string, linkSel: string, coverSel: string): string {
    const metaId: string = `ws-${Date.now()}`;
    const origin: string = WorkshopSession.originOf(url);
    const dir: string = WorkshopSession.dirOf(url);
    return `/**
 * 墨痕造源工坊自动生成（v0.11）
 * 站点：${url}
 * 生成时间：${new Date().toLocaleString()}
 * 已实现：列表解析（热门/最新/搜索共用同一列表页）
 * 待完善（TODO，可导出脚本继续编辑后经「导入插件」更新）：
 *   - 搜索关键词与翻页参数（fetchSearchManga / fetchList 的 page）
 *   - 详情页解析（fetchMangaDetails）
 *   - 章节列表解析（fetchChapterList）
 *   - 阅读页图片解析（fetchPageList / fetchPageImage）
 * 运行日志可在「图源管理 → 调试」查看。
 */

var BASE = ${JSON.stringify(origin)};
var DIR = ${JSON.stringify(dir)};
var LIST_URL = ${JSON.stringify(url)};
var UA = ${JSON.stringify(ua)};
var CONTAINER_SEL = ${JSON.stringify(containerSel)};
var TITLE_SEL = ${JSON.stringify(titleSel)};
var LINK_SEL = ${JSON.stringify(linkSel)};
var COVER_SEL = ${JSON.stringify(coverSel)};

function parseHtml(html) {
  return new DOMParser().parseFromString(html, 'text/html');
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

function elText(el) {
  return el ? (el.textContent || '').replace(/\\s+/g, ' ').trim() : '';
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

function extractEntry(card) {
  var tEl = pickEl(card, TITLE_SEL);
  var lEl = pickEl(card, LINK_SEL);
  var cEl = pickEl(card, COVER_SEL);
  return {
    title: tEl ? elText(tEl) : '',
    url: toAbs(resolveLink(lEl), DIR, BASE),
    cover: toAbs(resolveCover(cEl), DIR, BASE)
  };
}

var source = {
  meta: function () {
    return { id: ${JSON.stringify(metaId)}, name: ${JSON.stringify(name)}, lang: 'zh', version: 1 };
  },

  reqHeaders: function () {
    return {
      'User-Agent': UA,
      'Referer': BASE + '/',
      'Accept-Language': 'zh-CN,zh;q=0.9'
    };
  },

  /** 列表页抓取与解析（热门/最新/搜索共用） */
  fetchList: function () {
    return mochen.http.get(LIST_URL, this.reqHeaders()).then(function (r) {
      if (r.status < 200 || r.status >= 400) {
        throw new Error('HTTP ' + r.status + ' ' + LIST_URL);
      }
      var doc = parseHtml(r.body);
      var out = [];
      var cards = [];
      try {
        cards = doc.querySelectorAll(CONTAINER_SEL);
      } catch (e) {
        cards = [];
      }
      for (var i = 0; i < cards.length; i++) {
        var ex = extractEntry(cards[i]);
        if (!ex.url || !ex.title) {
          continue;
        }
        out.push({ url: ex.url, title: ex.title, thumbnailUrl: ex.cover });
      }
      mochen.log('list ok: ' + out.length + ' 条');
      return { mangas: out, hasNextPage: false };
    });
  },

  fetchPopularManga: function (page) {
    return this.fetchList();
  },

  fetchLatestUpdates: function (page) {
    return this.fetchList();
  },

  fetchSearchManga: function (page, query) {
    // TODO 拼接搜索参数；当前与列表页一致
    return this.fetchList();
  },

  fetchMangaDetails: function (manga) {
    // TODO 详情页解析（标题/作者/简介/封面）
    return Promise.resolve(manga);
  },

  fetchChapterList: function (manga) {
    // TODO 章节列表解析
    mochen.log('章节解析未实现（造源工坊骨架）');
    return Promise.resolve([]);
  },

  fetchPageList: function (chapter) {
    // TODO 阅读页图片解析
    return Promise.resolve([]);
  },

  fetchPageImage: function (chapter, page) {
    // TODO 阅读页单图解析
    return Promise.resolve({ imageUrl: '' });
  }
};
`;
  }
}
