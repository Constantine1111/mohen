/**
 * 墨痕 Mohen - 拷贝漫画图源
 * 指纹与 copymanga-copy20 扩展 v1.4.57 逐字段对齐（smali 反编译实证，2026-12）。
 *
 * 域名（v1.4.80 大陆专线族；国际服族全被 TLS 墙掐，勿用——见 DEVLOG 踩坑 #30/#31）：
 *   1. mapi.copy2000.site —— 唯一实测 netstack/curl/openssl 全放行的域，首选
 *   2. www.copy20.com / api.mangacopy.com —— 兜底（PC 侧被掐，设备侧留作保险）
 *   注意：api.2026copy/2025copy/manga2025/mapi.copy20 有 TLS 指纹墙（仅 OkHttp/浏览器放行，
 *   netstack 是 curl 系进不去，踩坑 #11/#15）；国际服 api.mangacopy.* 系 GFW/指纹双墙。
 *   copy4000/copy5000 风控最严（曾致 IP 进黑名单），彻底弃用。
 *
 * 请求头（其 HeadersKt/构造器实证）：桌面 Chrome UA + umstring(设备指纹) + source(空) +
 *   authorization: Token(空 token)。fork 已注释掉 version/region/platform 头——勿回加，
 *   多余头会被判「非官方客户端」触发 210（请到官网更新最新APP…等 1 小时）。
 *
 * 端点（query 与 fork 逐一对齐，platform 参数除搜索(=2)外全部移除）：
 * - 推荐:   GET /api/v3/recs?pos=3200102&limit&offset          -> results.list[{type, comic}]
 * - 最新:   GET /api/v3/update/newest?limit&offset              -> results.list[comic]
 * - 搜索:   GET /api/v3/search/comic?limit&offset&q&platform=2
 * - 详情:   GET /api/v3/comic2/{pathWord}                       -> results=comic
 * - 章节:   GET /api/v3/comic/{pathWord}/group/default/chapters?limit=500&offset
 * - 页面:   GET /api/v3/comic/{pathWord}/chapter2/{uuid}
 *           -> results.chapter{contents[{url}], words[]}（words 为 contents 的显示序）
 *
 * cpGet 容错：非 JSON（维护页/CDN 拦截）→ 轮换下一镜像；JSON 但 code!==200（210 风控等
 * 服务端明确拒绝）→ 直抛真实 message 不轮换（与 fork 一致，避免火上浇油）。
 *
 * 已知限制：
 * - 未登录：付费/锁定章节（is_lock/is_vip）读不了，返回空页面由 UI 提示
 * - 章节接口 500/页循环拉全；API 限频约 15 次/分钟
 * - 封面/正文图走 mangafun*.fun 系 CDN
 */

import { MangaStatus } from '../model/MangaModels';
import { createSChapter, createSManga, MangasPage, ReaderPage, SChapter, SManga } from '../model/SourceModels';
import { CatalogueSource } from './CatalogueSource';
import { HttpHelper } from './HttpHelper';
import { BusinessError } from '@kit.BasicServicesKit';

const CP_API_MIRRORS: string[] = [
  'https://mapi.copy2000.site',
  'https://www.copy20.com',
  'https://api.mangacopy.com'
];
/** 漫画/章节 URL 的构造域（仅用于拼 URL 与回解 pathWord/uuid，不参与请求） */
const CP_SITE: string = 'https://www.copy20.com';
const CP_PAGE_SIZE: number = 21;
const CP_CHAPTER_PAGE: number = 500;
/** 当前镜像下标（模块级状态，成功后固化） */
let cpMirrorIndex: number = 0;

/** 拷贝漫画 API 公共请求头（copymanga-copy20 v1.4.57 smali 实证：
 *  UA + umstring + source(空) + authorization: Token(空 token)；无 version/region/platform） */
function cpHeaders(): Record<string, string> {
  return {
    'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 ' +
      '(KHTML, like Gecko) Chrome/113.0.0.0 Safari/537.36',
    'umstring': 'b4c89ca4104ea9a97750314d791520ac',
    'source': '',
    'authorization': 'Token'
  };
}

/** 带容错的 GET：非 JSON（维护页/CDN 拦截）轮换镜像重试；
 *  JSON 但 code!==200（210 风控等服务端明确拒绝）直抛真实 message 不轮换 */
async function cpGet(path: string): Promise<string> {
  let lastErr: Error | null = null;
  for (let i = 0; i < CP_API_MIRRORS.length; i++) {
    const idx: number = (cpMirrorIndex + i) % CP_API_MIRRORS.length;
    cpMirrorIndex = idx;
    let body: string;
    try {
      body = await HttpHelper.getString(`${CP_API_MIRRORS[idx]}${path}`, cpHeaders());
    } catch (e) {
      const err = e as BusinessError;
      lastErr = new Error(`mirror ${CP_API_MIRRORS[idx]} failed: ${err.message}`);
      continue;
    }
    // 响应必须是 JSON 信封：维护页/CDN 拦截页（HTML）→ 换下一个镜像
    let raw: CpEnvelopeRaw;
    try {
      raw = JSON.parse(body) as CpEnvelopeRaw;
    } catch {
      lastErr = new Error(`mirror ${CP_API_MIRRORS[idx]} returned non-JSON body`);
      continue;
    }
    if (raw.code !== undefined && raw.code !== 200) {
      const msg: string = raw.message === undefined ? 'unknown' : raw.message;
      throw new Error(`CopyManga API code=${raw.code} ${msg}`);
    }
    return body;
  }
  cpMirrorIndex = 0;
  throw lastErr ?? new Error('copymanga all mirrors failed');
}

// ==================== 原始响应模型（JSON.parse 的目标类型） ====================

interface CpAuthorRaw {
  name?: string;
}

interface CpStatusRaw {
  display?: string;
  value?: number;
}

interface CpThemeRaw {
  name?: string;
}

/** 列表/详情通用的 comic 对象 */
interface CpComicRaw {
  name?: string;
  path_word?: string;
  cover?: string;
  brief?: string;
  author?: CpAuthorRaw[];
  theme?: CpThemeRaw[];
  status?: CpStatusRaw;
  popular?: number;
  datetime_updated?: string;
}

interface CpEnvelopeRaw {
  code?: number;
  message?: string;
}

/** comic 直排列表（搜索/最新） */
interface CpComicListResultsRaw {
  list?: CpComicRaw[];
  total?: number;
}

interface CpComicListEnvelopeRaw extends CpEnvelopeRaw {
  results?: CpComicListResultsRaw;
}

/** 排行列表：外层包一层 {comic, popular, sort} */
interface CpRankItemRaw {
  comic?: CpComicRaw;
  popular?: number;
}

interface CpRankListResultsRaw {
  list?: CpRankItemRaw[];
  total?: number;
}

interface CpRankEnvelopeRaw extends CpEnvelopeRaw {
  results?: CpRankListResultsRaw;
}

interface CpChapterRaw {
  uuid?: string;
  name?: string;
  index?: number;
  ordered?: number;
  datetime_created?: string;
  type?: number;
}

interface CpChapterListResultsRaw {
  list?: CpChapterRaw[];
  total?: number;
}

interface CpChapterListEnvelopeRaw extends CpEnvelopeRaw {
  results?: CpChapterListResultsRaw;
}

interface CpContentItemRaw {
  url?: string;
}

interface CpContentChapterRaw extends CpChapterRaw {
  contents?: CpContentItemRaw[];
  words?: number[];
}

interface CpContentResultsRaw {
  chapter?: CpContentChapterRaw;
  is_lock?: boolean;
  is_vip?: boolean;
}

interface CpContentEnvelopeRaw extends CpEnvelopeRaw {
  results?: CpContentResultsRaw;
}

/** 详情接口：results 直接是 comic 对象 */
interface CpDetailEnvelopeRaw extends CpEnvelopeRaw {
  results?: CpComicRaw;
}

// ==================== 文件级工具函数 ====================

function cpCheck(raw: CpEnvelopeRaw): void {
  if (raw.code === undefined || raw.code !== 200) {
    const msg: string = raw.message === undefined ? 'unknown' : raw.message;
    throw new Error(`CopyManga API code=${raw.code} ${msg}`);
  }
}

function cpStatusToEnum(status: CpStatusRaw | undefined): number {
  const display: string = status === undefined || status.display === undefined ? '' : status.display;
  if (display.includes('连载')) {
    return MangaStatus.ONGOING;
  }
  if (display.includes('完结')) {
    return MangaStatus.COMPLETED;
  }
  return MangaStatus.UNKNOWN;
}

function cpAuthorsJoin(author: CpAuthorRaw[] | undefined): string {
  if (author === undefined) {
    return '';
  }
  const names: string[] = [];
  for (const a of author) {
    if (typeof a.name === 'string' && a.name !== '') {
      names.push(a.name);
    }
  }
  return names.join('，');
}

function cpGenresOf(theme: CpThemeRaw[] | undefined): string {
  const names: string[] = [];
  if (theme !== undefined) {
    for (const t of theme) {
      if (typeof t.name === 'string' && t.name !== '') {
        names.push(t.name);
      }
    }
  }
  return JSON.stringify(names);
}

function cpDateToMs(datetime: string | undefined): number {
  if (typeof datetime !== 'string' || datetime === '') {
    return 0;
  }
  const ms: number = Date.parse(datetime);
  return Number.isNaN(ms) ? 0 : ms;
}

function cpPathWordFromUrl(url: string): string {
  const parts: string[] = url.split('/');
  return parts[parts.length - 1];
}

/** 章节 URL 形如 {site}/comic/{pathWord}/chapter/{uuid}，取倒数第 3 段 */
function cpChapterPathWord(url: string): string {
  const parts: string[] = url.split('/');
  if (parts.length < 3) {
    return '';
  }
  return parts[parts.length - 3];
}

function cpChapterUuid(url: string): string {
  const parts: string[] = url.split('/');
  return parts[parts.length - 1];
}

function cpComicToSManga(c: CpComicRaw): SManga {
  const pathWord: string = typeof c.path_word === 'string' ? c.path_word : '';
  const name: string = typeof c.name === 'string' ? c.name : '';
  const cover: string = typeof c.cover === 'string' ? c.cover : '';
  const m: SManga = createSManga(`${CP_SITE}/comic/${pathWord}`, name, cover);
  m.author = cpAuthorsJoin(c.author);
  m.status = cpStatusToEnum(c.status);
  if (typeof c.brief === 'string') {
    m.description = c.brief;
  }
  return m;
}

/** 从「第 xx 话」类名称解析章节号，失败回退 index */
function cpChapterNumber(c: CpChapterRaw): number {
  const name: string = typeof c.name === 'string' ? c.name : '';
  const match: RegExpMatchArray | null = name.match(/第\s*(\d+(?:\.\d+)?)/);
  if (match !== null && match.length > 1) {
    const n: number = Number.parseFloat(match[1]);
    if (!Number.isNaN(n)) {
      return n;
    }
  }
  return c.index === undefined ? 0 : c.index;
}

// ==================== 图源实现 ====================

export class CopyMangaSource extends CatalogueSource {
  private static readonly SOURCE_ID: number = 100003;

  getId(): number {
    return CopyMangaSource.SOURCE_ID;
  }

  getName(): string {
    return '拷贝漫画';
  }

  getLang(): string {
    return 'zh';
  }

  async fetchPopularManga(page: number): Promise<MangasPage> {
    const offset: number = (page - 1) * CP_PAGE_SIZE;
    // recs 推荐位（copy20 扩展方案）：ranks 端点对被标记 IP 直接 210，recs 宽松
    const json: string = await cpGet(`/api/v3/recs?pos=3200102&limit=${CP_PAGE_SIZE}&offset=${offset}`);
    const raw = JSON.parse(json) as CpRankEnvelopeRaw;
    cpCheck(raw);
    const result: MangasPage = new MangasPage();
    const list: SManga[] = [];
    if (raw.results !== undefined && raw.results.list !== undefined) {
      for (const item of raw.results.list) {
        if (item.comic !== undefined) {
          list.push(cpComicToSManga(item.comic));
        }
      }
    }
    result.mangas = list;
    result.hasNextPage = list.length >= CP_PAGE_SIZE;
    return result;
  }

  async fetchLatestUpdates(page: number): Promise<MangasPage> {
    const offset: number = (page - 1) * CP_PAGE_SIZE;
    const json: string = await cpGet(`/api/v3/update/newest?limit=${CP_PAGE_SIZE}&offset=${offset}`);
    const raw = JSON.parse(json) as CpComicListEnvelopeRaw;
    cpCheck(raw);
    const result: MangasPage = new MangasPage();
    const list: SManga[] = [];
    if (raw.results !== undefined && raw.results.list !== undefined) {
      for (const c of raw.results.list) {
        list.push(cpComicToSManga(c));
      }
    }
    result.mangas = list;
    result.hasNextPage = list.length >= CP_PAGE_SIZE;
    return result;
  }

  async fetchSearchManga(page: number, query: string): Promise<MangasPage> {
    const offset: number = (page - 1) * CP_PAGE_SIZE;
    const json: string = await cpGet(`/api/v3/search/comic?limit=${CP_PAGE_SIZE}` +
      `&offset=${offset}&q=${encodeURIComponent(query)}&platform=2`);
    const raw = JSON.parse(json) as CpComicListEnvelopeRaw;
    cpCheck(raw);
    const result: MangasPage = new MangasPage();
    const list: SManga[] = [];
    if (raw.results !== undefined && raw.results.list !== undefined) {
      for (const c of raw.results.list) {
        list.push(cpComicToSManga(c));
      }
    }
    result.mangas = list;
    result.hasNextPage = list.length >= CP_PAGE_SIZE;
    return result;
  }

  async fetchMangaDetails(manga: SManga): Promise<SManga> {
    const pathWord: string = cpPathWordFromUrl(manga.url);
    const json: string = await cpGet(`/api/v3/comic2/${pathWord}`);
    const raw = JSON.parse(json) as CpDetailEnvelopeRaw;
    cpCheck(raw);
    if (raw.results === undefined) {
      throw new Error('CopyManga detail missing comic');
    }
    const detailed: SManga = cpComicToSManga(raw.results);
    detailed.genre = cpGenresOf(raw.results.theme);
    detailed.initialized = true;
    return detailed;
  }

  async fetchChapterList(manga: SManga): Promise<SChapter[]> {
    const pathWord: string = cpPathWordFromUrl(manga.url);
    const list: SChapter[] = [];
    let offset: number = 0;
    // 500/页循环拉全，最多 5 页防失控（2500 章足够）
    for (let i = 0; i < 5; i++) {
      const json: string = await cpGet(`/api/v3/comic/${pathWord}/group/default/chapters` +
        `?limit=${CP_CHAPTER_PAGE}&offset=${offset}`);
      const raw = JSON.parse(json) as CpChapterListEnvelopeRaw;
      cpCheck(raw);
      const pageList: CpChapterRaw[] = raw.results === undefined || raw.results.list === undefined
        ? [] : raw.results.list;
      for (const c of pageList) {
        if (typeof c.uuid !== 'string' || c.uuid === '') {
          continue;
        }
        const name: string = typeof c.name === 'string' ? c.name : c.uuid;
        const ch: SChapter = createSChapter(
          `${CP_SITE}/comic/${pathWord}/chapter/${c.uuid}`, name, cpChapterNumber(c));
        ch.dateUpload = cpDateToMs(c.datetime_created);
        list.push(ch);
      }
      if (pageList.length < CP_CHAPTER_PAGE) {
        break;
      }
      offset += CP_CHAPTER_PAGE;
    }
    return list;
  }

  async fetchPageList(chapter: SChapter): Promise<ReaderPage[]> {
    const pathWord: string = cpChapterPathWord(chapter.url);
    const uuid: string = cpChapterUuid(chapter.url);
    const json: string = await cpGet(`/api/v3/comic/${pathWord}/chapter2/${uuid}`);
    const raw = JSON.parse(json) as CpContentEnvelopeRaw;
    cpCheck(raw);
    const results: CpContentResultsRaw | undefined = raw.results;
    if (results === undefined || results.chapter === undefined) {
      return [];
    }
    const contents: CpContentItemRaw[] = results.chapter.contents === undefined
      ? [] : results.chapter.contents;
    const words: number[] = results.chapter.words === undefined ? [] : results.chapter.words;
    // 按 words 重排显示顺序：words[i] 为 contents[i] 的显示位
    const ordered: CpContentItemRaw[] = contents.slice();
    if (words.length === contents.length) {
      const slots: (CpContentItemRaw | null)[] = [];
      for (let i = 0; i < contents.length; i++) {
        slots.push(null);
      }
      let placed: boolean = true;
      for (let i = 0; i < contents.length; i++) {
        const pos: number = words[i];
        if (pos < 0 || pos >= contents.length || slots[pos] !== null) {
          placed = false;
          break;
        }
        slots[pos] = contents[i];
      }
      if (placed) {
        for (let i = 0; i < slots.length; i++) {
          const item: CpContentItemRaw | null = slots[i];
          if (item === null) {
            placed = false;
            break;
          }
          ordered[i] = item;
        }
      }
      if (!placed) {
        for (let i = 0; i < contents.length; i++) {
          ordered[i] = contents[i];
        }
      }
    }
    const pages: ReaderPage[] = [];
    for (let i = 0; i < ordered.length; i++) {
      const rawUrl: string | undefined = ordered[i].url;
      const imageUrl: string = typeof rawUrl === 'string' ? rawUrl : '';
      if (imageUrl === '') {
        continue;
      }
      const p: ReaderPage = new ReaderPage();
      p.index = pages.length;
      p.imageUrl = imageUrl;
      pages.push(p);
    }
    return pages;
  }
}
