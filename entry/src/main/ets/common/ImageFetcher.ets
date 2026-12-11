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
 * - 缓存不做 LRU 淘汰（cacheDir 低存储时系统可回收），后续版本再补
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

  private static cacheDir(): string {
    return `${ImageFetcher.cacheRoot}/${CACHE_DIR_NAME}`;
  }

  /**
   * 按源取图（统一入口）：
   * 图片头 + 动态 DNS 规则均由源提供；两者皆无时直接返回原 URL。
   */
  public static async fetchForSource(url: string, src: CatalogueSource): Promise<string> {
    if (ImageFetcher.cacheRoot === '') {
      return url;
    }
    const headers: Record<string, string> = src.getImageHeaders();
    const rule: ImageResolveRule | null = await src.getImageResolve(ImageFetcher.hostOf(url));
    if (Object.keys(headers).length === 0 && rule === null) {
      return url;
    }
    const pending: Promise<string> | undefined = ImageFetcher.inflight.get(url);
    if (pending !== undefined) {
      return pending;
    }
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
    return `file://${filePath}`;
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
