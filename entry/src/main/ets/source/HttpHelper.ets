/**
 * 墨痕 Mohen - 网络层
 * 对应 Mihon 的 eu.kanade.tachiyomi.network (OkHttp 封装)。
 * 鸿蒙侧使用 @ohos.net.http。拦截器体系（Cloudflare bypass、rate limit 等）
 * 需要时再升级到 Remote Communication Kit (rcp)。
 */

import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';

const DEFAULT_UA: string = 'Mohen/0.3 (HarmonyOS)';
const HTTP_TAG: string = 'MohenHttp';
/** 网络层瞬时错误的最大重试次数（总尝试 = 1 + RETRY） */
const HTTP_MAX_RETRY: number = 2;
/** 重试退避基数，第 n 次重试等待 BASE * n 毫秒 */
const HTTP_RETRY_BASE_MS: number = 600;

export class HttpHelper {
  /** GET 请求，返回字符串响应体。网络层瞬时错误自动重试；非 2xx 应答不重试 */
  public static async getString(url: string, headers?: Record<string, string>): Promise<string> {
    const mergedHeaders: Record<string, string> = { 'User-Agent': DEFAULT_UA };
    if (headers !== undefined) {
      const keys = Object.keys(headers);
      for (const key of keys) {
        mergedHeaders[key] = headers[key];
      }
    }
    const options: http.HttpRequestOptions = {
      method: http.RequestMethod.GET,
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: 15000,
      readTimeout: 15000,
      header: mergedHeaders
    };
    let resp: http.HttpResponse | null = null;
    let lastErr: BusinessError | null = null;
    for (let attempt = 0; attempt <= HTTP_MAX_RETRY; attempt++) {
      try {
        resp = await HttpHelper.requestOnce(url, options);
        lastErr = null;
        break;
      } catch (e) {
        lastErr = e as BusinessError;
        hilog.warn(0x0000, HTTP_TAG,
          `attempt ${attempt} failed: code=${lastErr.code} msg=${lastErr.message} url=${url}`);
        if (attempt < HTTP_MAX_RETRY) {
          await HttpHelper.delay(HTTP_RETRY_BASE_MS * (attempt + 1));
        }
      }
    }
    if (lastErr !== null) {
      hilog.error(0x0000, HTTP_TAG,
        `request failed after retries: code=${lastErr.code} msg=${lastErr.message} url=${url}`);
      throw new Error(`HTTP request failed: code=${lastErr.code} ${lastErr.message} url=${url}`);
    }
    const response: http.HttpResponse = resp as http.HttpResponse;
    if (response.responseCode < 200 || response.responseCode >= 300) {
      hilog.error(0x0000, HTTP_TAG, `non-2xx: code=${response.responseCode} url=${url}`);
      throw new Error(`HTTP ${response.responseCode} for ${url}`);
    }
    const body = response.result;
    if (typeof body === 'string') {
      return body;
    }
    hilog.error(0x0000, HTTP_TAG, `unexpected body type url=${url}`);
    throw new Error(`Unexpected response body type for ${url}`);
  }

  /** 单次请求，请求句柄即用即毁 */
  private static async requestOnce(url: string, options: http.HttpRequestOptions): Promise<http.HttpResponse> {
    const req: http.HttpRequest = http.createHttp();
    try {
      return await req.request(url, options);
    } finally {
      req.destroy();
    }
  }

  private static delay(ms: number): Promise<void> {
    return new Promise<void>((resolve: (value: void) => void) => {
      setTimeout(() => {
        resolve();
      }, ms);
    });
  }
}
