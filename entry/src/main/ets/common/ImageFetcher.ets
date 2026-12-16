/**
 * 墨痕 Mohen - 图片带头下载与本地缓存
 * 对应 Mihon 的 Coil + source headersBuilder：部分图源（如漫画160）的
 * 封面/正文 CDN 校验 Referer/UA，Image 组件直连会 403/404。
 * 本模块把远程图片带头下载到 cacheDir/imgcache/ 下，返回 file:// URI。
 *
 * v0.9.1：新增 fetchForSource(url, src) 统一入口 ——
 *  - 源声明了图片头（getImageHeaders 非空）→ 带头下载（原有行为）
 *  - 源声明了动态 DNS 路由（getImageResolve 非 null，如哔咔分流）→
 *    rcp DynamicDnsRule 下载（重定向跨主机仍走分流 IP，等价 ChannelDns）
 *  - 两者皆无 → 返回原 URL（Image 组件直连）
 *
 * 约定：
 * - 命中缓存（文件已存在）直接返回，不重复下载
 * - 相同 URL 的并发请求合并为一次（in-flight 去重）
 * - v0.13 缓存优化：所有源（含无头直连源）统一落盘缓存，预加载可命中；
 *   容量上限 + FIFO 淘汰（按 mtime 升序删最旧），防缓存无限膨胀
 * - v0.13 预加载：preload(url, src) 后台预热，失败静默（不阻塞阅读器）
 */

import { fileIo } from '@kit.CoreFileKit';
import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { CatalogueSource } from '../source/CatalogueSource';
import { ImageResolveRule } from './HttpResolve';
import { JSRuntimeHub } from '../plugin/JSRuntimeHub';

const FETCH_TAG: string = 'MohenImage';
const CACHE_DIR_NAME: string = 'imgcache';
/** 缓存容量上限 512MB（超限淘汰最旧 20%，约 100MB 一批） */
const CACHE_LIMIT_BYTES: number = 512 * 1024 * 1024;
/** 每 N 次缓存写入触发一次容量检查（避免每次 stat 全目录） */
const TRIM_EVERY: number = 16;

/** 淘汰条目（路径 + 修改时间 + 大小） */
interface CacheEntry {
  path: string;
  mtime: number;
  size: number;
}

/** FNV-1a 32 位哈希，用于把 URL 映射为缓存文件名 */
function fnv1a(input: string, seed: number): string {
  let hash: number = seed >>> 0;
  for (let i = 0; i < input.length; i++) {
    hash ^= input.charCodeAt(i);
    hash = (hash * 0x01000193) >>> 0;
  }
  return hash.toString(16).padStart(8, '0');
}

export class ImageFetcher {
  /** 应用缓存根目录（由 Index aboutToAppear 注入 getContext(this).cacheDir） */
  private static cacheRoot: string = '';
  /** URL -> 下载中的 Promise，去重并发请求 */
  private static inflight: Map<string, Promise<string>> = new Map();
  /** 自上次容量检查以来的写入次数 */
  private static writesSinceTrim: number = 0;

  public static init(cacheDir: string): void {
    ImageFetcher.cacheRoot = cacheDir;
    try {
      const dir: string = ImageFetcher.cacheDir();
      if (!fileIo.accessSync(dir)) {
        fileIo.mkdirSync(dir, true);
      }
    } catch (e) {
      hilog.error(0x0000, FETCH_TAG, `init cache dir failed: ${(e as BusinessError).message}`);
    }
  }

  /**
   * 后台预热：把图下载进缓存（命中即跳过），失败静默。
   * 阅读器翻页前调用，使真正显示的 fetchForSource 直接命中 file://。
   */
  public static preload(url: string, src: CatalogueSource): void {
    if (url === '' || ImageFetcher.cacheRoot === '') {
      return;
    }
    ImageFetcher.fetchForSource(url, src).catch(() => {
      // 预热失败不影响显示，真正加载时 fetchForSource 会重试
    });
  }

  /**
   * 封面显示的同步安全地址（v0.13.1）：
   * - 缓存命中 → file://（带头下载完成）
   * - 源要求代理但尚未缓存 → ''（UI 用占位块，不把需认证的原始 URL 交给 Image 直连）
   * - 普通源 → 原 URL（可直连，异步下载只是加速）
   * 配合各列表页已存在的 fetchForSource 预取，缓存落地后调用方 Map 更新触发重渲染。
   */
  public static coverSrc(raw: string, cached: string | undefined, src: CatalogueSource | null): string {
    if (cached !== undefined && cached !== '') {
      return cached;
    }
    if (src !== null && src.coverNeedsProxy()) {
      return '';
    }
    return raw;
  }

  /** 清空图片缓存（设置页手动释放空间用；正在显示的内存图不受影响） */
  public static clearCache(): number {
    let removed: number = 0;
    try {
      const dir: string = ImageFetcher.cacheDir();
      if (!fileIo.accessSync(dir)) {
        return 0;
      }
      for (const name of fileIo.listFileSync(dir)) {
        if (!name.endsWith('.img')) {
          continue;
        }
        try {
          fileIo.unlinkSync(`${dir}/${name}`);
          removed++;
        } catch (e) {
          // 单文件删除失败跳过
        }
      }
    } catch (e) {
      hilog.warn(0x0000, FETCH_TAG, `clearCache failed: ${(e as BusinessError).message}`);
    }
    ImageFetcher.inflight.clear();
    return removed;
  }

  private static cacheDir(): string {
    return `${ImageFetcher.cacheRoot}/${CACHE_DIR_NAME}`;
  }

  /**
   * 按源取图（统一入口）：
   * v0.13 起所有源的图片都落盘缓存（含无头直连源），使翻页预热/回看命中本地，
   * 且封面/正文走同一条「带头 + 动态 DNS」通道行为一致。
   * 命中缓存直接返回 file://；同 URL 并发合并为一次下载。
   */
  public static async fetchForSource(url: string, src: CatalogueSource): Promise<string> {
    if (ImageFetcher.cacheRoot === '' || url.startsWith('file://')) {
      return url;
    }
    const pending: Promise<string> | undefined = ImageFetcher.inflight.get(url);
    if (pending !== undefined) {
      return pending;
    }
    const headers: Record<string, string> = src.getImageHeaders();
    const rule: ImageResolveRule | null = await src.getImageResolve(ImageFetcher.hostOf(url));
    const task: Promise<string> = ImageFetcher.download(url, headers, rule)
      .finally(() => {
        ImageFetcher.inflight.delete(url);
      });
    ImageFetcher.inflight.set(url, task);
    return task;
  }

  /**
   * 按源取图原始字节（v0.10 下载器入口）：
   * 与阅读器 fetchForSource 同一通道——源图片头 + rcp 动态 DNS 分流，
   * 保证 CF 源/防盗链/DNS 分流行为与阅读器完全一致；下载器自行决定落盘位置。
   */
  public static async fetchBytes(url: string, src: CatalogueSource): Promise<ArrayBuffer> {
    const headers: Record<string, string> = src.getImageHeaders();
    const rule: ImageResolveRule | null = await src.getImageResolve(ImageFetcher.hostOf(url));
    if (rule !== null) {
      return JSRuntimeHub.fetchImageViaRcp(url, headers, rule);
    }
    return ImageFetcher.downloadViaHttp(url, headers);
  }

  private static async download(url: string, headers: Record<string, string>,
    rule: ImageResolveRule | null): Promise<string> {
    const filePath: string = `${ImageFetcher.cacheDir()}/${ImageFetcher.fileName(url)}`;
    try {
      if (fileIo.accessSync(filePath)) {
        return `file://${filePath}`;
      }
    } catch (e) {
      // accessSync 异常按未命中处理，继续下载
    }
    let buf: ArrayBuffer;
    if (rule !== null) {
      buf = await JSRuntimeHub.fetchImageViaRcp(url, headers, rule);
    } else {
      buf = await ImageFetcher.downloadViaHttp(url, headers);
    }
    try {
      const fd: number = fileIo.openSync(filePath,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC).fd;
      try {
        fileIo.writeSync(fd, buf);
      } finally {
        fileIo.closeSync(fd);
      }
    } catch (e) {
      const err = e as BusinessError;
      throw new Error(`image cache write failed: ${err.message}`);
    }
    ImageFetcher.writesSinceTrim++;
    if (ImageFetcher.writesSinceTrim >= TRIM_EVERY) {
      ImageFetcher.writesSinceTrim = 0;
      ImageFetcher.trimCache();
    }
    return `file://${filePath}`;
  }

  /**
   * FIFO 容量淘汰：目录总大小超上限时按 mtime 升序删除最旧的一批，
   * 降到上限的 80% 即停（避免每批写入都触发一次删除）。
   */
  private static trimCache(): void {
    try {
      const dir: string = ImageFetcher.cacheDir();
      if (!fileIo.accessSync(dir)) {
        return;
      }
      const names: string[] = fileIo.listFileSync(dir);
      const entries: CacheEntry[] = [];
      let total: number = 0;
      for (const name of names) {
        if (!name.endsWith('.img')) {
          continue;
        }
        const path: string = `${dir}/${name}`;
        try {
          const stat: fileIo.Stat = fileIo.statSync(path);
          total += stat.size;
          entries.push({ path: path, mtime: stat.mtime, size: stat.size });
        } catch (e) {
          // stat 失败跳过
        }
      }
      if (total <= CACHE_LIMIT_BYTES) {
        return;
      }
      entries.sort((a: CacheEntry, b: CacheEntry): number => a.mtime - b.mtime);
      const target: number = Math.floor(CACHE_LIMIT_BYTES * 0.8);
      for (const entry of entries) {
        if (total <= target) {
          break;
        }
        try {
          fileIo.unlinkSync(entry.path);
          total -= entry.size;
        } catch (e) {
          // 删除失败跳过
        }
      }
      hilog.info(0x0000, FETCH_TAG, `cache trimmed to ${Math.floor(total / 1024 / 1024)}MB`);
    } catch (e) {
      hilog.warn(0x0000, FETCH_TAG, `trimCache failed: ${(e as BusinessError).message}`);
    }
  }

  /** 常规通道：@ohos.net.http 带头下载 */
  private static async downloadViaHttp(url: string,
    headers: Record<string, string>): Promise<ArrayBuffer> {
    const req: http.HttpRequest = http.createHttp();
    try {
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: 15000,
        readTimeout: 20000,
        header: headers
      };
      const resp: http.HttpResponse = await req.request(url, options);
      if (resp.responseCode < 200 || resp.responseCode >= 300) {
        throw new Error(`image HTTP ${resp.responseCode} for ${url}`);
      }
      if (!(resp.result instanceof ArrayBuffer)) {
        throw new Error(`image unexpected body type for ${url}`);
      }
      return resp.result;
    } catch (e) {
      const err = e as BusinessError;
      throw new Error(`image download failed: ${err.message} url=${url}`);
    } finally {
      req.destroy();
    }
  }

  /** 从 URL 提取主机名（纯字符串切片，避免正则/URL 解析兼容性） */
  private static hostOf(url: string): string {
    const schemeIdx: number = url.indexOf('://');
    if (schemeIdx < 0) {
      return '';
    }
    let rest: string = url.substring(schemeIdx + 3);
    const slashIdx: number = rest.indexOf('/');
    if (slashIdx >= 0) {
      rest = rest.substring(0, slashIdx);
    }
    const qIdx: number = rest.indexOf('?');
    if (qIdx >= 0) {
      rest = rest.substring(0, qIdx);
    }
    return rest;
  }

  /** URL -> 稳定缓存文件名：双 FNV 哈希 + 长度，规避中文/特殊字符路径 */
  private static fileName(url: string): string {
    return `${fnv1a(url, 0x811c9dc5)}${fnv1a(url, 0x9747b28c)}${url.length}.img`;
  }
}
