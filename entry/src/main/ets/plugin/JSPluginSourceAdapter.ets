/**
 * 墨痕 Mohen - JS 插件图源适配器（v0.4）
 * 把运行时中的 JS 插件适配成内置源同款的 CatalogueSource：
 * 各 fetch 方法经 JSRuntimeHub.invoke 进入插件，JSON 结果映射为 ArkTS 契约模型。
 * 插件方法集：meta / fetchPopularManga / fetchLatestUpdates / fetchSearchManga /
 * fetchMangaDetails / fetchChapterList / fetchPageList / fetchPageImage（与 CatalogueSource 对齐）。
 * 图片请求头由内置清单同步提供（UI 渲染前就绪），无需 JS 往返。
 */

import { CatalogueSource } from '../source/CatalogueSource';
import { FilterDef, FilterOption, MangasPage, ReaderPage, SChapter, SManga,
  createSChapter, createSManga } from '../model/SourceModels';
import { ImageResolveRule } from '../common/HttpResolve';
import { JSRuntimeHub } from './JSRuntimeHub';
import { PluginManifestEntry } from './PluginManager';

/** 插件返回的漫画条目 */
interface JsMangaItem {
  url: string;
  title?: string;
  thumbnailUrl?: string;
}

/** 插件返回的列表页 */
interface JsMangasPage {
  mangas?: JsMangaItem[];
  hasNextPage?: boolean;
}

/** 插件返回的详情 */
interface JsMangaDetails {
  url?: string;
  title?: string;
  author?: string;
  artist?: string;
  description?: string;
  genre?: string[];
  status?: number;
  thumbnailUrl?: string;
}

/** 插件返回的章节条目 */
interface JsChapterItem {
  url: string;
  name?: string;
  dateUpload?: number;
  chapterNumber?: number;
}

/** 插件返回的阅读页条目 */
interface JsPageItem {
  index?: number;
  url?: string;
  imageUrl?: string;
}

/** 插件 fetchPageImage 返回的单页图片地址 */
interface JsPageImage {
  imageUrl?: string;
}

export class JSPluginSourceAdapter extends CatalogueSource {
  private entry: PluginManifestEntry;
  private pluginKey: string;
  private readyPromise: Promise<void>;
  private readyResolve: (value: void) => void = (): void => {
  };
  private readyReject: (err: Error) => void = (): void => {
  };
  /** imageResolve 结果缓存（host -> 规则；null = 该源图片不路由） */
  private resolveCache: Map<string, ImageResolveRule | null> = new Map();
  private resolveInflight: Map<string, Promise<ImageResolveRule | null>> = new Map();

  constructor(entry: PluginManifestEntry) {
    super();
    this.entry = entry;
    this.pluginKey = `p${entry.id}`;
    this.readyPromise = new Promise<void>(
      (resolve: (value: void) => void, reject: (err: Error) => void) => {
        this.readyResolve = resolve;
        this.readyReject = reject;
      });
  }

  /** 插件注入并通过 meta 校验后由 PluginManager 调用 */
  public markReady(): void {
    this.readyResolve();
  }

  /** 装载失败时解除等待，使后续 fetch 快速失败 */
  public markFailed(err: Error): void {
    this.readyReject(err);
  }

  /** 仓库更新后由 PluginManager 调用：刷新展示名与图片请求头（id/key 不变，收藏/进度不脱链） */
  public updateMeta(name: string, imageHeaders: Record<string, string>): void {
    this.entry.name = name;
    this.entry.imageHeaders = imageHeaders;
  }

  public getPluginKey(): string {
    return this.pluginKey;
  }

  public getId(): number {
    return this.entry.id;
  }

  public getName(): string {
    return this.entry.name;
  }

  public getLang(): string {
    return this.entry.lang;
  }

  public getImageHeaders(): Record<string, string> {
    return this.entry.imageHeaders;
  }

  /** 图片动态 DNS 路由（v0.9.1）：懒调插件 imageResolve(host)，按 host 缓存；老插件无此方法降级 null */
  public async getImageResolve(host: string): Promise<ImageResolveRule | null> {
    const cached: ImageResolveRule | null | undefined = this.resolveCache.get(host);
    if (cached !== undefined) {
      return cached;
    }
    let pending: Promise<ImageResolveRule | null> | undefined = this.resolveInflight.get(host);
    if (pending === undefined) {
      pending = this.fetchImageResolve(host);
      this.resolveInflight.set(host, pending);
    }
    return pending;
  }

  private async fetchImageResolve(host: string): Promise<ImageResolveRule | null> {
    let rule: ImageResolveRule | null = null;
    try {
      const raw: string = await this.callRaw('imageResolve', [host]);
      const trimmed: string = raw.trim();
      if (trimmed.startsWith('{')) {
        const doc: Record<string, Object> = JSON.parse(trimmed) as Record<string, Object>;
        const suffix: Object | undefined = doc['hostSuffix'];
        const ip: Object | undefined = doc['ip'];
        if (typeof suffix === 'string' && suffix !== '' && typeof ip === 'string' && ip !== '') {
          rule = { hostSuffix: suffix, ip: ip };
        }
      }
    } catch (e) {
      rule = null;
    }
    this.resolveCache.set(host, rule);
    this.resolveInflight.delete(host);
    return rule;
  }

  /** 插件 fetchFilterList 解析结果缓存（成功后缓存；失败不缓存下次重试） */
  private filterListCache: FilterDef[] | null = null;

  public async fetchPopularManga(page: number, filters?: Record<string, Object>): Promise<MangasPage> {
    return this.fetchMangas('fetchPopularManga', page, filters ?? {});
  }

  public async fetchLatestUpdates(page: number, filters?: Record<string, Object>): Promise<MangasPage> {
    return this.fetchMangas('fetchLatestUpdates', page, filters ?? {});
  }

  public async fetchSearchManga(page: number, query: string,
    filters?: Record<string, Object>): Promise<MangasPage> {
    const f: Record<string, Object> = filters ?? {};
    const raw: string = await this.callRaw('fetchSearchManga', [page, query, f]);
    const doc: JsMangasPage = JSON.parse(raw) as JsMangasPage;
    return toMangasPage(doc);
  }

  /**
   * 源筛选器声明（v0.9.3 对齐 Mihon Filter.kt 渲染分支）：
   * 懒调插件 fetchFilterList 解析为 FilterDef[]，type ∈ select/text/checkbox/header/separator；
   * 老插件无此方法 / 解析失败 → 空表（UI 无筛选栏）；成功结果缓存至插件重挂。
   */
  public async getFilterList(): Promise<FilterDef[]> {
    if (this.filterListCache !== null) {
      return this.filterListCache;
    }
    let out: FilterDef[] = [];
    try {
      const raw: string = await this.callRaw('fetchFilterList', []);
      const arr: object[] = JSON.parse(raw) as object[];
      if (Array.isArray(arr)) {
        for (const item of arr) {
          const parsed: FilterDef | null = parseFilterDef(item);
          if (parsed !== null) {
            out.push(parsed);
          }
        }
      }
      this.filterListCache = out;
    } catch (e) {
      out = [];
    }
    return out;
  }

  public async fetchMangaDetails(manga: SManga): Promise<SManga> {
    const raw: string = await this.callRaw('fetchMangaDetails', [manga]);
    const d: JsMangaDetails = JSON.parse(raw) as JsMangaDetails;
    const detailed: SManga = createSManga(
      typeof d.url === 'string' && d.url !== '' ? d.url : manga.url,
      typeof d.title === 'string' && d.title !== '' ? d.title : manga.title,
      typeof d.thumbnailUrl === 'string' && d.thumbnailUrl !== '' ? d.thumbnailUrl : manga.thumbnailUrl);
    if (typeof d.author === 'string') {
      detailed.author = d.author;
    }
    if (typeof d.artist === 'string') {
      detailed.artist = d.artist;
    }
    if (typeof d.description === 'string') {
      detailed.description = d.description;
    }
    if (Array.isArray(d.genre)) {
      detailed.genre = JSON.stringify(d.genre);
    }
    if (typeof d.status === 'number') {
      detailed.status = d.status;
    }
    detailed.initialized = true;
    return detailed;
  }

  public async fetchChapterList(manga: SManga): Promise<SChapter[]> {
    const raw: string = await this.callRaw('fetchChapterList', [manga]);
    const list: JsChapterItem[] = JSON.parse(raw) as JsChapterItem[];
    const out: SChapter[] = [];
    if (Array.isArray(list)) {
      for (const item of list) {
        if (typeof item.url !== 'string' || item.url === '') {
          continue;
        }
        const num: number = typeof item.chapterNumber === 'number' ? item.chapterNumber : 0;
        const chapter: SChapter = createSChapter(item.url, item.name ?? '', num);
        chapter.dateUpload = typeof item.dateUpload === 'number' ? item.dateUpload : 0;
        out.push(chapter);
      }
    }
    return out;
  }

  public async fetchPageList(chapter: SChapter): Promise<ReaderPage[]> {
    const raw: string = await this.callRaw('fetchPageList', [chapter]);
    const list: JsPageItem[] = JSON.parse(raw) as JsPageItem[];
    const out: ReaderPage[] = [];
    if (Array.isArray(list)) {
      for (const item of list) {
        const page: ReaderPage = new ReaderPage();
        page.index = typeof item.index === 'number' ? item.index : out.length;
        page.url = item.url ?? '';
        page.imageUrl = item.imageUrl ?? '';
        out.push(page);
      }
    }
    out.sort((a: ReaderPage, b: ReaderPage): number => a.index - b.index);
    return out;
  }

  /**
   * 单页图片地址懒解析（插件方法 fetchPageImage）。
   * fetchPageList 只带回页结构时由阅读器逐页调用；失败返回空串，UI 显示占位。
   */
  public async fetchPageImageUrl(chapter: SChapter, page: ReaderPage): Promise<string> {
    const item: JsPageItem = {
      index: page.index,
      url: page.url,
      imageUrl: page.imageUrl
    };
    try {
      const raw: string = await this.callRaw('fetchPageImage', [chapter, item]);
      const trimmed: string = raw.trim();
      /** 容错：插件可能直接返回字符串地址（而非 { imageUrl } 对象） */
      if (trimmed.startsWith('"')) {
        const direct: string = JSON.parse(trimmed) as string;
        return typeof direct === 'string' ? direct : '';
      }
      const doc: JsPageImage = JSON.parse(trimmed) as JsPageImage;
      return typeof doc.imageUrl === 'string' ? doc.imageUrl : '';
    } catch (e) {
      return '';
    }
  }

  private async fetchMangas(method: string, page: number,
    filters: Record<string, Object>): Promise<MangasPage> {
    const raw: string = await this.callRaw(method, [page, filters]);
    const doc: JsMangasPage = JSON.parse(raw) as JsMangasPage;
    return toMangasPage(doc);
  }

  private async callRaw(method: string, args: Object[]): Promise<string> {
    await this.readyPromise;
    return JSRuntimeHub.invoke(this.pluginKey, method, args);
  }
}

function toMangasPage(doc: JsMangasPage): MangasPage {
  const out: MangasPage = new MangasPage();
  out.hasNextPage = doc.hasNextPage === true;
  if (Array.isArray(doc.mangas)) {
    for (const item of doc.mangas) {
      if (typeof item.url !== 'string' || item.url === '') {
        continue;
      }
      out.mangas.push(createSManga(item.url, item.title ?? '', item.thumbnailUrl ?? ''));
    }
  }
  return out;
}

/**
 * 解析插件 fetchFilterList 的单个筛选器声明（v0.9.3，对齐 Mihon Filter.kt 分支）：
 * select / text / checkbox / header / separator；def 兼容 string（select/text）与
 * boolean（checkbox）；不认识的 type 或缺必填字段的条目丢弃（null）。
 */
function parseFilterDef(item: object): FilterDef | null {
  const rec: Record<string, Object> = item as Record<string, Object>;
  const type: Object | undefined = rec['type'];
  const t: string = typeof type === 'string' && type !== '' ? type : 'select';
  const title: Object | undefined = rec['title'];
  if (typeof title !== 'string') {
    return null;
  }
  if (t === 'header' || t === 'separator') {
    return { type: t, key: '', title: title, options: [], def: '', defChecked: false, hint: '' };
  }
  const key: Object | undefined = rec['key'];
  if (typeof key !== 'string' || key === '') {
    return null;
  }
  const def: Object | undefined = rec['def'];
  const hint: Object | undefined = rec['hint'];
  if (t === 'checkbox') {
    return {
      type: t, key: key, title: title, options: [], def: '',
      defChecked: def === true, hint: ''
    };
  }
  if (t === 'text') {
    return {
      type: t, key: key, title: title, options: [],
      def: typeof def === 'string' ? def : '',
      defChecked: false, hint: typeof hint === 'string' ? hint : ''
    };
  }
  if (t !== 'select') {
    return null;
  }
  const options: FilterOption[] = [];
  const optArr: object[] = rec['options'] as object[];
  if (Array.isArray(optArr)) {
    for (const opt of optArr) {
      const optRec: Record<string, Object> = opt as Record<string, Object>;
      const label: Object | undefined = optRec['label'];
      const value: Object | undefined = optRec['value'];
      if (typeof label === 'string' && typeof value === 'string') {
        options.push({ label: label, value: value });
      }
    }
  }
  if (options.length === 0) {
    return null;
  }
  return {
    type: t, key: key, title: title, options: options,
    def: typeof def === 'string' ? def : options[0].value,
    defChecked: false, hint: ''
  };
}
