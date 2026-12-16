/**
 * 墨痕 Mohen - WebDAV 图源（v0.13，覆盖 SMB/NAS 场景）
 * 纯原生 http 模块实现（不依赖 JS 插件沙箱），因此前台自动检查更新也能跑。
 * 目录约定与本地源一致（作品/章节/图片 + ComicInfo.xml 可选）：
 * - rootPath 下子目录 = 作品；作品下子目录 = 章；作品根散图 = 「散图」章
 * - 图片白名单同 IMAGE_EXTS；cover.* 不当页
 * - 页 imageUrl 是 WebDAV 文件直链，经 getImageHeaders 带 Basic 认证取图
 *
 * PROPFIND（Depth:1）返回 multistatus XML，用正则解析 <d:response> 的
 * href / resourcetype(collection) / getcontentlength，避免引入 XML 三方库。
 * WebDAV 标准方法经 http.HttpRequestOptions.customMethod 下发（API 官方支持）。
 */

import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { util } from '@kit.ArkTS';
import { CatalogueSource } from './CatalogueSource';
import { IMAGE_EXTS } from '../common/DownloadManager';
import { FilterDef, MangasPage, PageState, ReaderPage, SChapter, SManga,
  createSManga, createSChapter } from '../model/SourceModels';
import { MangaStatus, UpdateStrategy } from '../model/MangaModels';
import { WebDAVServer } from './WebDAVStore';

const TAG: string = 'MohenWebDAV';
const LOOSE_SUFFIX: string = '::loose';

/** PROPFIND 解析出的一条目录项 */
interface DavEntry {
  /** 解码后的资源名（路径末段） */
  name: string;
  /** 相对 root 的资源路径（用于拼接子请求） */
  rel: string;
  isDir: boolean;
  size: number;
}

/** Basic 认证头值缓存（每次配置不变） */
function basicAuth(user: string, pass: string): string {
  if (user === '' && pass === '') {
    return '';
  }
  const encoder: util.TextEncoder = new util.TextEncoder();
  const bytes: Uint8Array = encoder.encodeInto(`${user}:${pass}`);
  return `Basic ${new util.Base64Helper().encodeToStringSync(bytes)}`;
}

function isImageName(name: string): boolean {
  if (name.startsWith('.')) {
    return false;
  }
  const dot: number = name.lastIndexOf('.');
  if (dot <= 0) {
    return false;
  }
  return IMAGE_EXTS.indexOf(name.substring(dot + 1).toLowerCase()) >= 0;
}

function isCoverName(name: string): boolean {
  const dot: number = name.lastIndexOf('.');
  return dot > 0 && name.substring(0, dot).toLowerCase() === 'cover';
}

function naturalCompare(a: string, b: string): number {
  const na: number = Number(a.replace(/[^0-9]/g, ''));
  const nb: number = Number(b.replace(/[^0-9]/g, ''));
  if (!isNaN(na) && !isNaN(nb) && na !== nb) {
    return na - nb;
  }
  return a < b ? -1 : a > b ? 1 : 0;
}

/** 目录列表缓存项 */
class ListCacheEntry {
  at: number = 0;
  entries: DavEntry[] = [];

  constructor(at: number, entries: DavEntry[]) {
    this.at = at;
    this.entries = entries;
  }
}

export class WebDAVSource extends CatalogueSource {
  private server: WebDAVServer;
  private auth: string;
  /** 目录列表缓存：rel 路径 -> 条目（5 分钟，避免列表/详情/章节重复 PROPFIND） */
  private listCache: Map<string, ListCacheEntry> = new Map();

  constructor(server: WebDAVServer) {
    super();
    this.server = server;
    this.auth = basicAuth(server.username, server.password);
  }

  getId(): number {
    return this.server.id;
  }

  /** 封面直链需 Basic 认证，未经 ImageFetcher 下载时 Image 直连会 401，须走本地代理 */
  coverNeedsProxy(): boolean {
    return true;
  }

  getName(): string {
    return this.server.name;
  }

  getLang(): string {
    return 'other';
  }

  /** 图片直链需要 Basic 认证（Basic 头 + 常规 UA） */
  getImageHeaders(): Record<string, string> {
    const h: Record<string, string> = {
      'User-Agent': 'Mozilla/5.0'
    };
    if (this.auth !== '') {
      h['Authorization'] = this.auth;
    }
    return h;
  }

  fetchPopularManga(page: number, filters?: Record<string, Object>): Promise<MangasPage> {
    return this.listWorks('');
  }

  fetchLatestUpdates(page: number, filters?: Record<string, Object>): Promise<MangasPage> {
    return this.listWorks('');
  }

  fetchSearchManga(page: number, query: string,
    filters?: Record<string, Object>): Promise<MangasPage> {
    return this.listWorks(query.trim().toLowerCase());
  }

  async fetchMangaDetails(manga: SManga): Promise<SManga> {
    const s: SManga = createSManga(manga.url, manga.title, manga.thumbnailUrl);
    s.author = manga.author;
    s.artist = manga.artist;
    s.description = manga.description;
    s.genre = manga.genre;
    s.status = manga.status;
    s.updateStrategy = UpdateStrategy.ALWAYS_UPDATE;
    s.initialized = true;
    /** 封面：作品目录下 cover.*，否则第一章第一张图 */
    try {
      const entries: DavEntry[] = await this.propfind(manga.url);
      const cover: DavEntry | undefined = entries.find((e: DavEntry): boolean =>
        !e.isDir && isCoverName(e.name));
      if (cover !== undefined) {
        s.thumbnailUrl = this.entryUrl(cover);
      } else {
        const dirs: DavEntry[] = entries.filter((e: DavEntry): boolean => e.isDir);
        dirs.sort((a: DavEntry, b: DavEntry): number => naturalCompare(a.name, b.name));
        for (const dir of dirs) {
          const children: DavEntry[] = await this.propfind(dir.rel);
          const imgs: DavEntry[] = children.filter((e: DavEntry): boolean =>
            !e.isDir && isImageName(e.name) && !isCoverName(e.name));
          if (imgs.length > 0) {
            imgs.sort((a: DavEntry, b: DavEntry): number => naturalCompare(a.name, b.name));
            s.thumbnailUrl = this.entryUrl(imgs[0]);
            break;
          }
        }
      }
    } catch (e) {
      hilog.warn(0x0000, TAG, `details failed: ${(e as Error).message}`);
    }
    return s;
  }

  async fetchChapterList(manga: SManga): Promise<SChapter[]> {
    const entries: DavEntry[] = await this.propfind(manga.url);
    const dirs: DavEntry[] = entries.filter((e: DavEntry): boolean => e.isDir);
    dirs.sort((a: DavEntry, b: DavEntry): number => naturalCompare(a.name, b.name));
    const chapters: SChapter[] = [];
    let index: number = 0;
    for (const dir of dirs) {
      chapters.push(createSChapter(dir.rel, dir.name, index));
      index++;
    }
    const loose: boolean = entries.some((e: DavEntry): boolean =>
      !e.isDir && isImageName(e.name) && !isCoverName(e.name));
    if (loose) {
      chapters.push(createSChapter(`${manga.url}${LOOSE_SUFFIX}`, '散图', index));
    }
    return chapters;
  }

  async fetchPageList(chapter: SChapter): Promise<ReaderPage[]> {
    let dirUrl: string = chapter.url;
    if (dirUrl.endsWith(LOOSE_SUFFIX)) {
      dirUrl = dirUrl.substring(0, dirUrl.length - LOOSE_SUFFIX.length);
    }
    const entries: DavEntry[] = await this.propfind(dirUrl);
    const imgs: DavEntry[] = entries.filter((e: DavEntry): boolean =>
      !e.isDir && isImageName(e.name) && !isCoverName(e.name));
    imgs.sort((a: DavEntry, b: DavEntry): number => naturalCompare(a.name, b.name));
    return imgs.map((e: DavEntry, i: number): ReaderPage => {
      const p: ReaderPage = new ReaderPage();
      p.index = i;
      p.imageUrl = this.entryUrl(e);
      p.state = PageState.READY;
      return p;
    });
  }

  async getFilterList(): Promise<FilterDef[]> {
    return [];
  }

  // ==================== WebDAV 内部 ====================

  /** 根地址（去尾斜杠）+ rootPath */
  private baseUrl(): string {
    const base: string = this.server.url.replace(/\/+$/, '');
    const root: string = this.server.rootPath.replace(/^\/+|\/+$/g, '');
    return root === '' ? base : `${base}/${root}`;
  }

  /** 条目绝对 URL（rel 在解析时已规范为绝对地址，直接返回） */
  private entryUrl(entry: DavEntry): string {
    return entry.rel;
  }

  private originOf(url: string): string {
    const idx: number = url.indexOf('://');
    if (idx < 0) {
      return url;
    }
    const rest: string = url.substring(idx + 3);
    const slash: number = rest.indexOf('/');
    return `${url.substring(0, idx + 3)}${slash < 0 ? rest : rest.substring(0, slash)}`;
  }

  /** 列出作品（root 下子目录；query 为空=全部） */
  private async listWorks(query: string): Promise<MangasPage> {
    const result: MangasPage = new MangasPage();
    try {
      const entries: DavEntry[] = await this.propfind(this.baseUrl());
      const dirs: DavEntry[] = entries.filter((e: DavEntry): boolean => e.isDir);
      dirs.sort((a: DavEntry, b: DavEntry): number => naturalCompare(a.name, b.name));
      for (const dir of dirs) {
        if (query !== '' && dir.name.toLowerCase().indexOf(query) < 0) {
          continue;
        }
        const s: SManga = createSManga(dir.rel, dir.name, '');
        s.status = MangaStatus.UNKNOWN;
        s.updateStrategy = UpdateStrategy.ALWAYS_UPDATE;
        result.mangas.push(s);
      }
    } catch (e) {
      hilog.warn(0x0000, TAG, `listWorks failed: ${(e as Error).message}`);
    }
    result.hasNextPage = false;
    return result;
  }

  /**
   * PROPFIND Depth:1 列目录，解析 multistatus。
   * @param url 目录（或作品）完整 URL
   */
  private async propfind(url: string): Promise<DavEntry[]> {
    const hit = this.listCache.get(url);
    if (hit !== undefined && Date.now() - hit.at < 5 * 60 * 1000) {
      return hit.entries;
    }
    const req: http.HttpRequest = http.createHttp();
    try {
      const headers: Record<string, string> = {
        'Depth': '1',
        'Content-Type': 'application/xml; charset=utf-8'
      };
      if (this.auth !== '') {
        headers['Authorization'] = this.auth;
      }
      const resp: http.HttpResponse = await req.request(url, {
        method: http.RequestMethod.GET,
        customMethod: 'PROPFIND',
        header: headers,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 15000,
        readTimeout: 20000
      });
      if (resp.responseCode < 200 || resp.responseCode >= 300) {
        throw new Error(`PROPFIND ${resp.responseCode} ${url}`);
      }
      const xml: string = typeof resp.result === 'string' ? resp.result : String(resp.result);
      const origin: string = this.originOf(this.server.url.replace(/\/+$/, ''));
      const entries: DavEntry[] = WebDAVSource.parseMultiStatus(xml, url, origin);
      this.listCache.set(url, new ListCacheEntry(Date.now(), entries));
      return entries;
    } finally {
      req.destroy();
    }
  }

  /** 解析 multistatus XML：<d:response> 块内 href + resourcetype/collection。
   *  href 统一规范为绝对 URL（拼 origin），后续作品/章/图片直链都用它。 */
  private static parseMultiStatus(xml: string, requestUrl: string, origin: string): DavEntry[] {
    const out: DavEntry[] = [];
    const responseRe: RegExp = /<(?:d:)?response\b[^>]*>([\s\S]*?)<\/(?:d:)?response>/gi;
    let m: RegExpExecArray | null = responseRe.exec(xml);
    while (m !== null) {
      const block: string = m[1];
      const hrefMatch: RegExpExecArray | null = /<(?:d:)?href\b[^>]*>([\s\S]*?)<\/(?:d:)?href>/i.exec(block);
      if (hrefMatch !== null) {
        let href: string = hrefMatch[1].trim();
        try {
          href = decodeURIComponent(href);
        } catch (e) {
          // 保留原样
        }
        const self: boolean = WebDAVSource.sameUrl(href, requestUrl);
        if (!self) {
          const isDir: boolean = /<(?:d:)?resourcetype\b[^>]*>[\s\S]*?<(?:\/?)(?:d:)?collection\b/i.test(block);
          const sizeMatch: RegExpExecArray | null =
            /<(?:d:)?getcontentlength\b[^>]*>([\s\S]*?)<\/(?:d:)?getcontentlength>/i.exec(block);
          const size: number = sizeMatch !== null ? Number(sizeMatch[1].trim()) || 0 : 0;
          const name: string = WebDAVSource.lastSegment(href);
          let abs: string = href;
          if (href.startsWith('http://') || href.startsWith('https://')) {
            abs = href;
          } else if (href.startsWith('/')) {
            abs = `${origin}${href}`;
          } else {
            abs = `${origin}/${href}`;
          }
          if (name !== '') {
            out.push({ name: name, rel: abs, isDir: isDir, size: size });
          }
        }
      }
      m = responseRe.exec(xml);
    }
    return out;
  }

  /** href 是否就是请求目录自身：两边都取「去协议+去尾斜杠」后比较结尾 */
  private static sameUrl(href: string, requestUrl: string): boolean {
    const strip = (s: string): string => s.replace(/^https?:\/\//i, '').replace(/\/+$/, '');
    const h: string = strip(href);
    const r: string = strip(requestUrl);
    if (h === r) {
      return true;
    }
    return h.length > 0 && r.endsWith(h);
  }

  private static lastSegment(path: string): string {
    const s: string = path.replace(/\/+$/, '');
    return s.substring(s.lastIndexOf('/') + 1);
  }
}
