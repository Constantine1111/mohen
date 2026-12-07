/**
 * 墨痕 Mohen - JS 插件运行时中枢（v0.4）
 * 隐藏 Web 组件（JSPluginHost）加载 rawfile plugin/runtime.html 作为 JS 沙箱：
 *  - 插件脚本在页面内执行，window.mochen 暴露宿主 API（http.get / log）
 *  - JS -> 原生：javaScriptProxy mohenBridge（httpGet / onResult / log）
 *  - 原生 -> JS：runJavaScript 注入 __mohenHost.invoke / loadPlugin / onHttpResult
 * 网络请求走原生 @ohos.net.http，宿主侧维护按 host 隔离的 cookie jar：
 * 采集响应 Set-Cookie，后续同 host 请求自动回放 ——
 * 90mh 这类「403 + JS 跳转挑战」站点靠重试时携带挑战 cookie 通过。
 */

import { webview } from '@kit.ArkWeb';
import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { WebNavChannel, WebNavResult } from './WebNavChannel';
import { DebugLogHub } from '../common/DebugLogHub';

const RT_TAG: string = 'MohenJSRT';
/** 单次跨端调用超时（页面列表含逐页解析，上限放宽） */
const INVOKE_TIMEOUT_MS: number = 120000;
/** 运行时 Web 就绪等待上限 */
const READY_TIMEOUT_MS: number = 30000;
/** 单次插件 HTTP 请求超时 */
const HTTP_TIMEOUT_MS: number = 15000;

/** 一次跨端调用的等待句柄 */
interface RuntimeCall {
  resolve: (value: string) => void;
  reject: (err: Error) => void;
  timer: number;
}

/** 运行时就绪等待者 */
interface ReadyWaiter {
  resolve: (value: void) => void;
  reject: (err: Error) => void;
}

/** mochen.http.get 成功载荷 */
interface HttpOkData {
  status: number;
  body: string;
}

/** 回给 JS 的 http 信封（成功） */
interface HttpOkEnvelope {
  ok: boolean;
  data: HttpOkData;
}

/** 回给 JS 的 http 信封（失败） */
interface HttpErrEnvelope {
  ok: boolean;
  error: string;
}

/** JS 侧 invoke 结果信封 */
interface InvokeEnvelope {
  ok: boolean;
  data?: Object;
  error?: string;
}

/** 注册到 window.mohenBridge 的桥对象（javaScriptProxy，主线程回调） */
export class MohenPluginBridge {
  public httpGet(callId: string, url: string, headersJson: string): void {
    JSRuntimeHub.onBridgeHttpGet(callId, url, headersJson);
  }

  public onResult(callId: string, payload: string): void {
    JSRuntimeHub.onBridgeResult(callId, payload);
  }

  public log(msg: string): void {
    DebugLogHub.log('JS', 'plugin', msg);
  }
}

export class JSRuntimeHub {
  private static controller: webview.WebviewController | null = null;
  private static bridge: MohenPluginBridge = new MohenPluginBridge();
  private static webReady: boolean = false;
  private static readyWaiters: ReadyWaiter[] = [];
  private static readyTimer: number = -1;
  private static calls: Map<string, RuntimeCall> = new Map();
  private static callSeq: number = 0;
  /** host -> cookie 名值对（Set-Cookie 采集 / 请求回放） */
  private static cookieJars: Map<string, Record<string, string>> = new Map();

  public static getBridge(): MohenPluginBridge {
    return JSRuntimeHub.bridge;
  }

  /** JSPluginHost 的 Web controller 挂载后调用（onControllerAttached） */
  public static attachController(controller: webview.WebviewController): void {
    JSRuntimeHub.controller = controller;
    hilog.info(0x0000, RT_TAG, 'controller attached');
  }

  /** runtime.html 加载完成（onPageEnd）后调用一次 */
  public static markWebReady(): void {
    if (JSRuntimeHub.webReady) {
      return;
    }
    JSRuntimeHub.webReady = true;
    if (JSRuntimeHub.readyTimer >= 0) {
      clearTimeout(JSRuntimeHub.readyTimer);
      JSRuntimeHub.readyTimer = -1;
    }
    const waiters: ReadyWaiter[] = JSRuntimeHub.readyWaiters;
    JSRuntimeHub.readyWaiters = [];
    for (const waiter of waiters) {
      waiter.resolve();
    }
    hilog.info(0x0000, RT_TAG, 'runtime ready');
  }

  /** 把插件脚本注入沙箱（脚本内顶层定义 source 对象） */
  public static async loadPlugin(pluginKey: string, code: string): Promise<void> {
    await JSRuntimeHub.waitWebReady();
    DebugLogHub.log('I', 'plugin', `装载插件 ${pluginKey} (${code.length}B)`);
    const script: string =
      `__mohenHost.loadPlugin(${JSON.stringify(pluginKey)}, ${JSON.stringify(code)});`;
    await JSRuntimeHub.submit(script);
  }

  /**
   * 调用插件方法，返回其 JSON 序列化结果。
   * args 为参数数组（number / string / 契约对象），整体 JSON 传参。
   */
  public static async invoke(pluginKey: string, method: string, args: Object[]): Promise<string> {
    const t0: number = Date.now();
    await JSRuntimeHub.waitWebReady();
    hilog.info(0x0000, 'MohenInvoke', `invoke -> ${method} (after ready ${Date.now() - t0}ms)`);
    DebugLogHub.log('D', 'invoke', `→ ${pluginKey}.${method}`);
    JSRuntimeHub.callSeq += 1;
    const callId: string = `c${JSRuntimeHub.callSeq}`;
    const resultPromise: Promise<string> = new Promise<string>(
      (resolve: (value: string) => void, reject: (err: Error) => void) => {
        const timer: number = setTimeout(() => {
          JSRuntimeHub.calls.delete(callId);
          DebugLogHub.log('E', 'invoke', `超时 ${pluginKey}.${method} (${INVOKE_TIMEOUT_MS}ms)`);
          reject(new Error(`调用超时: ${pluginKey}.${method}`));
        }, INVOKE_TIMEOUT_MS);
        const call: RuntimeCall = {
          resolve: (payload: string): void => {
            clearTimeout(timer);
            resolve(payload);
          },
          reject: (err: Error): void => {
            clearTimeout(timer);
            reject(err);
          },
          timer: timer
        };
        JSRuntimeHub.calls.set(callId, call);
      });
    const script: string = `__mohenHost.invoke(${JSON.stringify(callId)}, ${JSON.stringify(pluginKey)}, ` +
      `${JSON.stringify(method)}, ${JSON.stringify(JSON.stringify(args))});`;
    try {
      await JSRuntimeHub.submit(script);
    } catch (e) {
      const pending: RuntimeCall | undefined = JSRuntimeHub.calls.get(callId);
      if (pending !== undefined) {
        JSRuntimeHub.calls.delete(callId);
        clearTimeout(pending.timer);
      }
      const err = e as BusinessError;
      throw new Error(`脚本提交失败: ${err.message}`);
    }
    const result: string = await resultPromise;
    hilog.info(0x0000, 'MohenInvoke', `invoke <- ${method} ok in ${Date.now() - t0}ms len=${result.length}`);
    DebugLogHub.log('D', 'invoke', `← ${method} 完成 ${Date.now() - t0}ms len=${result.length}`);
    return result;
  }

  private static waitWebReady(): Promise<void> {
    return new Promise<void>(
      (resolve: (value: void) => void, reject: (err: Error) => void) => {
        if (JSRuntimeHub.webReady) {
          resolve();
          return;
        }
        const waiter: ReadyWaiter = { resolve: resolve, reject: reject };
        JSRuntimeHub.readyWaiters.push(waiter);
        if (JSRuntimeHub.readyTimer < 0) {
          JSRuntimeHub.readyTimer = setTimeout(() => {
            if (JSRuntimeHub.webReady) {
              return;
            }
            const waiters: ReadyWaiter[] = JSRuntimeHub.readyWaiters;
            JSRuntimeHub.readyWaiters = [];
            for (const w of waiters) {
              w.reject(new Error('JS 运行时初始化超时'));
            }
          }, READY_TIMEOUT_MS);
        }
      });
  }

  private static async submit(script: string): Promise<void> {
    const controller: webview.WebviewController | null = JSRuntimeHub.controller;
    if (controller === null || !JSRuntimeHub.webReady) {
      throw new Error('JS 运行时未就绪');
    }
    await controller.runJavaScript(script);
  }

  /** mochenBridge.onResult 入口（桥回调，仅 JSRuntimeHub 体系内使用） */
  public static onBridgeResult(callId: string, payload: string): void {
    const call: RuntimeCall | undefined = JSRuntimeHub.calls.get(callId);
    if (call === undefined) {
      hilog.warn(0x0000, RT_TAG, `未找到调用 ${callId}`);
      return;
    }
    JSRuntimeHub.calls.delete(callId);
    let envelope: InvokeEnvelope;
    try {
      envelope = JSON.parse(payload) as InvokeEnvelope;
    } catch (e) {
      call.reject(new Error(`调用结果解析失败: ${payload.substring(0, 120)}`));
      return;
    }
    if (envelope.ok === true) {
      call.resolve(JSON.stringify(envelope.data ?? null));
    } else {
      call.reject(new Error(envelope.error ?? '插件调用失败'));
    }
  }

  /** mochenBridge.httpGet 入口（桥回调，仅 JSRuntimeHub 体系内使用） */
  public static onBridgeHttpGet(callId: string, url: string, headersJson: string): void {
    JSRuntimeHub.execHttp(callId, url, headersJson)
      .catch((e: BusinessError) => {
        hilog.error(0x0000, RT_TAG, `http 执行异常: ${e.message}`);
      });
  }

  private static async execHttp(callId: string, url: string, headersJson: string): Promise<void> {
    const t0: number = Date.now();
    let headers: Record<string, string> = {};
    try {
      headers = JSON.parse(headersJson) as Record<string, string>;
    } catch (e) {
      const errEnv: HttpErrEnvelope = { ok: false, error: '请求头解析失败' };
      await JSRuntimeHub.respondHttp(callId, JSON.stringify(errEnv));
      return;
    }
    const host: string = JSRuntimeHub.hostOf(url);
    const merged: Record<string, string> = {};
    const jar: Record<string, string> | undefined = JSRuntimeHub.cookieJars.get(host);
    if (jar !== undefined) {
      merged['Cookie'] = JSRuntimeHub.cookieHeader(jar);
    }
    const keys: string[] = Object.keys(headers);
    for (const key of keys) {
      merged[key] = headers[key];
    }
    const req: http.HttpRequest = http.createHttp();
    try {
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: HTTP_TIMEOUT_MS,
        readTimeout: HTTP_TIMEOUT_MS,
        header: merged
      };
      const resp: http.HttpResponse = await req.request(url, options);
      JSRuntimeHub.harvestCookies(host, resp.header);
      if (typeof resp.result === 'string') {
        let status: number = resp.responseCode;
        let body: string = resp.result;
        DebugLogHub.log('D', 'http', `GET ${status} ${url} ${Date.now() - t0}ms ${body.length}B`);
        if (JSRuntimeHub.isChallengeBody(status, body)) {
          hilog.info(0x0000, RT_TAG, `cf challenge, fallback web nav: ${url}`);
          DebugLogHub.log('W', 'http', `CF 挑战，转 Web 导航: ${url}`);
          const navResult: WebNavResult = await WebNavChannel.fetchViaWeb(url, headers);
          if (navResult.ok) {
            JSRuntimeHub.mergeCookieHeader(host, navResult.cookies);
            status = 200;
            body = navResult.body;
            DebugLogHub.log('I', 'http', `Web 导航通过 ${url} ${body.length}B`);
          } else {
            DebugLogHub.log('W', 'http', `Web 导航失败 ${url}`);
          }
        }
        const okEnv: HttpOkEnvelope = {
          ok: true,
          data: { status: status, body: body }
        };
        await JSRuntimeHub.respondHttp(callId, JSON.stringify(okEnv));
      } else {
        const errEnv: HttpErrEnvelope = { ok: false, error: '响应体非文本' };
        await JSRuntimeHub.respondHttp(callId, JSON.stringify(errEnv));
      }
    } catch (e) {
      const err = e as BusinessError;
      DebugLogHub.log('E', 'http', `GET 失败 ${url} ${Date.now() - t0}ms: ${err.code} ${err.message}`);
      const errEnv: HttpErrEnvelope = {
        ok: false,
        error: `网络请求失败: ${err.code} ${err.message}`
      };
      await JSRuntimeHub.respondHttp(callId, JSON.stringify(errEnv));
    } finally {
      req.destroy();
    }
  }

  private static async respondHttp(callId: string, payloadJson: string): Promise<void> {
    const script: string =
      `__mohenHost.onHttpResult(${JSON.stringify(callId)}, ${JSON.stringify(payloadJson)});`;
    try {
      await JSRuntimeHub.submit(script);
    } catch (e) {
      hilog.error(0x0000, RT_TAG, `http 结果回传失败: ${callId}`);
    }
  }

  private static hostOf(url: string): string {
    let rest: string = url;
    if (rest.startsWith('https://')) {
      rest = rest.substring(8);
    } else if (rest.startsWith('http://')) {
      rest = rest.substring(7);
    }
    const slash: number = rest.indexOf('/');
    return slash >= 0 ? rest.substring(0, slash) : rest;
  }

  /** Cloudflare 挑战页判定（managed challenge 信标 / 403 + Just a moment） */
  private static isChallengeBody(status: number, body: string): boolean {
    if (body.indexOf('_cf_chl_opt') >= 0 || body.indexOf('challenge-platform') >= 0) {
      return true;
    }
    return status === 403 && body.indexOf('Just a moment') >= 0;
  }

  /** Web 导航通道回灌的 cookie（"a=1; b=2" 形式）合入原生 jar */
  public static mergeCookieHeader(host: string, cookieStr: string): void {
    if (host === '' || cookieStr === '') {
      return;
    }
    const parts: string[] = cookieStr.split(';');
    JSRuntimeHub.storeCookieLines(host, parts);
  }

  private static cookieHeader(jar: Record<string, string>): string {
    const parts: string[] = [];
    const keys: string[] = Object.keys(jar);
    for (const key of keys) {
      parts.push(`${key}=${jar[key]}`);
    }
    return parts.join('; ');
  }

  private static harvestCookies(host: string, rawHeader: Object): void {
    if (host === '') {
      return;
    }
    const headerRecord: Record<string, Object> =
      JSON.parse(JSON.stringify(rawHeader)) as Record<string, Object>;
    const keys: string[] = Object.keys(headerRecord);
    for (const key of keys) {
      if (key.toLowerCase() !== 'set-cookie') {
        continue;
      }
      const value: Object = headerRecord[key];
      let lines: string[] = [];
      if (typeof value === 'string') {
        lines = JSRuntimeHub.splitCookieLines(value);
      } else {
        lines = JSON.parse(JSON.stringify(value)) as string[];
      }
      JSRuntimeHub.storeCookieLines(host, lines);
    }
  }

  /** 多条 Set-Cookie 可能以换行或逗号合并；逗号拆分避开 Expires 内的逗号 */
  private static splitCookieLines(value: string): string[] {
    let lines: string[] = value.split('\n');
    if (lines.length === 1 && lines[0].indexOf(',') >= 0) {
      lines = lines[0].split(/,(?=\s*[^;=,\s]+=[^;,]*)/);
    }
    return lines;
  }

  private static storeCookieLines(host: string, lines: string[]): void {
    let jar: Record<string, string> | undefined = JSRuntimeHub.cookieJars.get(host);
    if (jar === undefined) {
      jar = {};
      JSRuntimeHub.cookieJars.set(host, jar);
    }
    for (const line of lines) {
      const pair: string = line.split(';')[0].trim();
      const eq: number = pair.indexOf('=');
      if (eq <= 0) {
        continue;
      }
      const name: string = pair.substring(0, eq).trim();
      const val: string = pair.substring(eq + 1).trim();
      if (name !== '' && val !== '') {
        jar[name] = val;
      }
    }
  }
}
