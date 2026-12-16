/**
 * 墨痕 Mohen - 图源抽象基类
 * 对应 Mihon source-api 的 CatalogueSource + HttpSource 契约。
 * 内置图源直接继承本类；未来的 JS 插件图源在适配层实现同样的方法集。
 */

import { FilterDef, MangasPage, ReaderPage, SChapter, SManga } from '../model/SourceModels';
import { ImageResolveRule } from '../common/HttpResolve';

export abstract class CatalogueSource {
  /** 图源唯一 ID（上游用 name+lang 的 MD5 前缀；内置源用 10 万起的固定段） */
  abstract getId(): number;

  abstract getName(): string;

  /** BCP-47 语言标签 */
  abstract getLang(): string;

  /**
   * 列表方法（v0.9.2 起带可选 filters：源筛选器的用户选择表，
   * 值为 string（select/text）或 boolean（checkbox））。
   * 对齐 Mihon：筛选只作用于 fetchSearchManga（Search listing）；
   * filters 缺省 = 无筛选，子类/老插件不接该参数即忽略，完全向后兼容。
   */
  abstract fetchPopularManga(page: number, filters?: Record<string, Object>): Promise<MangasPage>;

  abstract fetchLatestUpdates(page: number, filters?: Record<string, Object>): Promise<MangasPage>;

  abstract fetchSearchManga(page: number, query: string,
    filters?: Record<string, Object>): Promise<MangasPage>;

  /** 拉取漫画详情（封面/简介/作者/状态等） */
  abstract fetchMangaDetails(manga: SManga): Promise<SManga>;

  /** 拉取章节列表 */
  abstract fetchChapterList(manga: SManga): Promise<SChapter[]>;

  /** 拉取某一章的页面列表 */
  abstract fetchPageList(chapter: SChapter): Promise<ReaderPage[]>;

  /**
   * 单页图片地址懒解析：fetchPageList 未带回 imageUrl 的页由阅读器逐页调用。
   * 默认实现直接返回页上已有地址（内置源 fetchPageList 一次性带回全部地址）；
   * JS 插件源覆盖本方法走运行时 fetchPageImage。
   */
  fetchPageImageUrl(chapter: SChapter, page: ReaderPage): Promise<string> {
    return Promise.resolve(page.imageUrl);
  }

  /**
   * 图片（封面/正文）请求需要附加的头（如 Referer / UA 防盗链）。
   * 返回空对象表示图片可直连加载（Image 组件直接用远程 URL）；
   * 非空时 UI 层需经 ImageFetcher 带头下载到本地 file:// 再显示。
   * 对应 Mihon 的 headersBuilder()（Coil 加载图片时注入）。
   */
  getImageHeaders(): Record<string, string> {
    const empty: Record<string, string> = {};
    return empty;
  }

  /**
   * 图片请求动态 DNS 路由规则（v0.9.1）：非 null 时封面/正文图经 rcp
   * DynamicDnsRule 下载（host 以 hostSuffix 结尾即连 ip，重定向跨主机同样生效），
   * 等价 Mihon Picacomic 的 ChannelDns（公共 DNS 污染源靠分流 IP 闭环）。
   * 返回 null 表示图片走常规通道（直连或带头下载）。
   */
  public async getImageResolve(host: string): Promise<ImageResolveRule | null> {
    return null;
  }

  /**
   * 封面是否必须经 ImageFetcher 带头下载到本地后才能显示（v0.13.1）。
   * 默认 false：未缓存时可直连原始 URL（普通源直连即可显示，头仅防盗链优化）。
   * 返回 true 的源（如需 Basic 认证的 WebDAV）：原始 URL 无头直连必然 401/403，
   * UI 在 file:// 缓存就绪前须显示占位块，不得把原始 URL 交给 Image 组件。
   */
  public coverNeedsProxy(): boolean {
    return false;
  }

  /**
   * 源筛选器声明（v0.9.2，对应 Mihon getFilterList）：返回空数组 = 该源无筛选栏。
   * JS 插件源懒调插件 fetchFilterList；老插件无此方法降级空表。
   */
  public async getFilterList(): Promise<FilterDef[]> {
    return [];
  }
}
