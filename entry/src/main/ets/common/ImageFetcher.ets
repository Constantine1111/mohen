/**
 * 墨痕 Mohen - 图片带头下载与本地缓存
 * 对应 Mihon 的 Coil + source headersBuilder：部分图源（如漫画160）的
 * 封面/正文 CDN 校验 Referer/UA，Image 组件直连会 403/404。
 * 本模块把远程图片带头下载到 cacheDir/imgcache/ 下，返回 file:// URI。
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
   * 带头下载图片到缓存文件，返回 file:// URI。
   * headers 为空对象时直接返回原 URL（直连场景）。
   */
  public static async fetchToFile(url: string, headers: Record<string, string>): Promise<string> {
    const keys: string[] = Object.keys(headers);
    if (keys.length === 0 || ImageFetcher.cacheRoot === '') {
      return url;
    }
    const pending: Promise<string> | undefined = ImageFetcher.inflight.get(url);
    if (pending !== undefined) {
      return pending;
    }
    const task: Promise<string> = ImageFetcher.download(url, headers)
      .finally(() => {
        ImageFetcher.inflight.delete(url);
      });
    ImageFetcher.inflight.set(url, task);
    return task;
  }

  private static async download(url: string, headers: Record<string, string>): Promise<string> {
    const filePath: string = `${ImageFetcher.cacheDir()}/${ImageFetcher.fileName(url)}`;
    try {
      if (fileIo.accessSync(filePath)) {
        return `file://${filePath}`;
      }
    } catch (e) {
      // accessSync 异常按未命中处理，继续下载
    }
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
      const fd: number = fileIo.openSync(filePath,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC).fd;
      try {
        fileIo.writeSync(fd, resp.result);
      } finally {
        fileIo.closeSync(fd);
      }
      return `file://${filePath}`;
    } finally {
      req.destroy();
    }
  }

  /** URL -> 稳定缓存文件名：双 FNV 哈希 + 长度，规避中文/特殊字符路径 */
  private static fileName(url: string): string {
    return `${fnv1a(url, 0x811c9dc5)}${fnv1a(url, 0x9747b28c)}${url.length}.img`;
  }
}
