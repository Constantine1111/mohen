/**
 * 墨痕 Mohen - Web 导航通道（v0.4.1）
 * 应对 Cloudflare Managed Challenge 等「原生 http + cookie 重试」过不去的挑战：
 * 由隐藏 Web（ArkWeb 引擎）真实导航目标 URL —— 挑战 JS 在引擎内执行并通过后，
 * 抽取最终页面 outerHTML 返回，并把 WebCookieManager 中的 cookie 回灌原生 jar。
 *
 * 约定：
 * - 请求串行排队（单个导航 Web），单请求超时 25s
 * - 挑战通过探测：onPageEnd 后查 document.title / window._cf_chl_opt，
 *   未通过则等待挑战自动跳转触发的下一个 onPageEnd（最多 8 次）
 * - 通道未挂载 / 探测失败时 ok:false 快速失败，调用方保留原生响应
 */

import { webview } from '@kit.ArkWeb';
import { hilog } from '@kit.PerformanceAnalysisKit';

const NAV_TAG: string = 'MohenWebNav';
const NAV_TIMEOUT_MS: number = 25000;
const MAX_PAGE_ENDS: number = 8;

/** Web 导航取页结果 */
export interface WebNavResult {
  ok: boolean;
  body: string;
  cookies: string;
}

/** 一次导航任务 */
interface NavJob {
  url: string;
  headers: Array<webview.WebHeader>;
  ua: string;
  resolve: (r: WebNavResult) => void;
  timer: number;
  pageEnds: number;
}

export class WebNavChannel {
  private static controller: webview.WebviewController | null = null;
  private static queue: NavJob[] = [];
  private static current: NavJob | null = null;
  private static uaSet: boolean = false;

  /** JSPluginHost 中导航 Web 的 controller 挂载后调用 */
  public static attachController(controller: webview.WebviewController): void {
    WebNavChannel.controller = controller;
    hilog.info(0x0000, NAV_TAG, 'nav controller attached');
  }

  /** 经隐藏 Web 导航抓取页面（含挑战自动通过）；headers 建议带插件 UA */
  public static fetchViaWeb(url: string, headers: Record<string, string>): Promise<WebNavResult> {
    return new Promise<WebNavResult>((resolve: (r: WebNavResult) => void) => {
      const headerList: Array<webview.WebHeader> = [];
      const keys: string[] = Object.keys(headers);
      let ua: string = '';
      for (const key of keys) {
        const h: webview.WebHeader = { headerKey: key, headerValue: headers[key] };
        headerList.push(h);
        if (key.toLowerCase() === 'user-agent') {
          ua = headers[key];
        }
      }
      const job: NavJob = {
        url: url,
        headers: headerList,
        ua: ua,
        resolve: resolve,
        timer: -1,
        pageEnds: 0
      };
      WebNavChannel.queue.push(job);
      WebNavChannel.pump();
    });
  }

  /** 导航 Web onPageEnd：探测挑战是否已通过 */
  public static onPageEnd(): void {
    const job: NavJob | null = WebNavChannel.current;
    const controller: webview.WebviewController | null = WebNavChannel.controller;
    if (job === null || controller === null) {
      return;
    }
    job.pageEnds += 1;
    const probe: string =
      "encodeURIComponent(document.title + '~#~' + (window._cf_chl_opt ? 'CF' : 'OK'))";
    controller.runJavaScript(probe)
      .then((encoded: string) => {
        const decoded: string = decodeURIComponent(encoded);
        const marker: string = decoded.length >= 2 ? decoded.substring(decoded.length - 2) : '';
        const challenged: boolean = marker === 'CF' || decoded.indexOf('Just a moment') >= 0;
        if (!challenged) {
          WebNavChannel.extractAndFinish();
        } else if (job.pageEnds >= MAX_PAGE_ENDS) {
          WebNavChannel.failCurrent('challenge not passed');
        }
      })
      .catch(() => {
        WebNavChannel.failCurrent('probe failed');
      });
  }

  /** 导航 Web onErrorReceive：仅主文档错误视为失败（子资源错误常见，忽略） */
  public static onErrorReceive(isMainFrame: boolean, url: string, code: number): void {
    if (isMainFrame && WebNavChannel.current !== null) {
      WebNavChannel.failCurrent(`main frame error ${code} ${url}`);
    }
  }

  private static pump(): void {
    if (WebNavChannel.current !== null) {
      return;
    }
    const jobMaybe: NavJob | undefined = WebNavChannel.queue.shift();
    if (jobMaybe === undefined) {
      return;
    }
    const controller: webview.WebviewController | null = WebNavChannel.controller;
    if (controller === null) {
      jobMaybe.resolve({ ok: false, body: '', cookies: '' });
      return;
    }
    const job: NavJob = jobMaybe;
    WebNavChannel.current = job;
    WebNavChannel.ensureUa(controller, job.ua);
    job.timer = setTimeout(() => {
      WebNavChannel.failCurrent('timeout');
    }, NAV_TIMEOUT_MS);
    try {
      controller.loadUrl(job.url, job.headers);
    } catch (e) {
      WebNavChannel.failCurrent('loadUrl failed');
    }
  }

  private static ensureUa(controller: webview.WebviewController, ua: string): void {
    if (WebNavChannel.uaSet || ua === '') {
      return;
    }
    try {
      controller.setCustomUserAgent(ua);
      WebNavChannel.uaSet = true;
    } catch (e) {
      hilog.warn(0x0000, NAV_TAG, 'setCustomUserAgent failed');
    }
  }

  private static extractAndFinish(): void {
    const job: NavJob | null = WebNavChannel.current;
    const controller: webview.WebviewController | null = WebNavChannel.controller;
    if (job === null || controller === null) {
      return;
    }
    controller.runJavaScript('encodeURIComponent(document.documentElement.outerHTML)')
      .then((encoded: string) => {
        const body: string = decodeURIComponent(encoded);
        let cookies: string = '';
        try {
          cookies = webview.WebCookieManager.fetchCookieSync(job.url);
        } catch (e) {
          cookies = '';
        }
        hilog.info(0x0000, NAV_TAG, `nav ok: ${job.url} (${body.length}B)`);
        WebNavChannel.finish({ ok: true, body: body, cookies: cookies });
      })
      .catch(() => {
        WebNavChannel.failCurrent('extract failed');
      });
  }

  private static finish(result: WebNavResult): void {
    const job: NavJob | null = WebNavChannel.current;
    if (job === null) {
      return;
    }
    clearTimeout(job.timer);
    WebNavChannel.current = null;
    job.resolve(result);
    WebNavChannel.pump();
  }

  private static failCurrent(reason: string): void {
    const job: NavJob | null = WebNavChannel.current;
    if (job === null) {
      return;
    }
    hilog.warn(0x0000, NAV_TAG, `nav failed: ${reason} ${job.url}`);
    WebNavChannel.finish({ ok: false, body: '', cookies: '' });
  }
}
