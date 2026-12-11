/**
 * 墨痕 Mohen - JS 插件运行时中枢（v0.4 起，v0.8 加 post/prefs/resolve 通道）
 * 隐藏 Web 组件（JSPluginHost）加载 rawfile plugin/runtime.html 作为 JS 沙箱：
 *  - 插件脚本在页面内执行，loadPlugin 注入按插件隔离的 mochen（http/prefs/log）
 *  - JS -> 原生：javaScriptProxy mohenBridge（httpGet/httpPost/prefsGet/prefsSet/onResult/log）
 *  - 原生 -> JS：runJavaScript 注入 __mohenHost.invoke / loadPlugin / onHttpResult
 * v0.8 新增：
 *  - mochen.http.post（JSON body POST）
 *  - mochen.prefs.get/set（PluginPrefsStore 按插件键隔离持久化）
 *  - opts.resolve（rcp StaticDnsRule 域名→IP 直连，SNI 仍为域名）——
 *    哔咔这类「公共 DNS 污染/失效，官方 App 靠 init 分流 IP + 自定义 DNS」的
 *    站点靠它在不改系统网络的前提下走通（等价 OkHttp ChannelDns）。
 * 网络请求走原生 @ohos.net.http，宿主侧维护按 host 隔离的 cookie jar：
 * 采集响应 Set-Cookie，后续同 host 请求自动回放 ——
 * 90mh 这类「403 + JS 跳转挑战」站点靠重试时携带挑战 cookie 通过。
 */

import { webview } from '@kit.ArkWeb';
import { http } from '@kit.NetworkKit';
import { rcp } from '@kit.RemoteCommunicationKit';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { util } from '@kit.ArkTS';
import { WebNavChannel, WebNavResult } from './WebNavChannel';
import { DebugLogHub } from '../common/DebugLogHub';
import { PluginPrefsStore, PrefsValue } from './PluginPrefsStore';
import { ImageResolveRule } from '../common/HttpResolve';

const RT_TAG: string = 'MohenJSRT';
/** 单次跨端调用默认超时（meta/reqHeaders/fetchPageImage 等轻调用） */
const INVOKE_TIMEOUT_MS: number = 25000;
/** 重方法超时：列表/详情/章节/页列表含多次 HTTP + 逐页解析，放宽 */
const HEAVY_INVOKE_TIMEOUT_MS: number = 45000;
/** 重方法名单（按插件契约方法名精确匹配） */
const HEAVY_INVOKE_METHODS: string[] = [
  'fetchPopularManga', 'fetchLatestUpdates', 'fetchSearchManga',
  'fetchMangaDetails', 'fetchChapterList', 'fetchPageList', 'fetchFilterList'
];
/** 运行时 Web 就绪等待上限 */
const READY_TIMEOUT_MS: number = 30000;
/** 单次插件 HTTP 请求超时 */
const HTTP_TIMEOUT_MS: number = 15000;
/** 图片 rcp 通道传输超时（大图放宽） */
const IMG_TRANSFER_TIMEOUT_MS: number = 30000;

/** 图片通道手动重定向上限（autoRedirect 已关） */
const IMG_MAX_REDIRECTS: number = 5;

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

/** mochen.http 成功载荷 */
interface HttpOkData {
  status: number;
  body: string;
}

/** 回给 JS 的桥信封（成功，http 与 prefs 共用；prefs 的 data 为原始值） */
interface BridgeOkEnvelope {
  ok: boolean;
  data: Object | null;
}

/** 回给 JS 的桥信封（失败） */
interface BridgeErrEnvelope {
  ok: boolean;
  error: string;
}

/** JS 侧 invoke 结果信封 */
interface InvokeEnvelope {
  ok: boolean;
  data?: Object;
  error?: string;
}

/** mochen.http opts.resolve：域名→固定 IP 直连（SNI/Host 仍为域名） */
export interface HttpResolveRule {
  host: string;
  ip: string;
  port: number;
}

/** mochen.http 调用选项 */
interface HttpCallOpts {
  resolve?: HttpResolveRule;
}

/** 注册到 window.mohenBridge 的桥对象（javaScriptProxy，主线程回调）。
 *  安全模型（v0.9.6）：prefs 通道不信任 JS 传入的任何插件标识——
 *  - prefsGet/prefsSet 第二参为 loadPlugin 时原生铸发的随机 token，
 *    桥层经 token→pid 映射定归属；token 不匹配一律拒绝。
 *  - 恶意插件即便直接调 mohenBridge，也只能凭自己的 token 读写自己的偏好，
 *    无法跨插件读取凭证（如哔咔账密）。 */
export class MohenPluginBridge {
  public httpGet(callId: string, url: string, headersJson: string, optsJson: string): void {
    JSRuntimeHub.onBridgeHttp(callId, 'GET', url, '', headersJson, optsJson);
  }

  public httpPost(callId: string, url: string, body: string, headersJson: string, optsJson: string): void {
    JSRuntimeHub.onBridgeHttp(callId, 'POST', url, body, headersJson, optsJson);
  }

  public prefsGet(callId: string, token: string, key: string, defJson: string): void {
    JSRuntimeHub.onBridgePrefsGet(callId, token, key, defJson);
  }

  public prefsSet(callId: string, token: string, key: string, valueJson: string): void {
    JSRuntimeHub.onBridgePrefsSet(callId, token, key, valueJson);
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
  /** app 上下文（PluginManager.init 注入，prefs 读写用） */
  private static appContext: common.Context | null = null;
  /** resolve 规则 -> rcp 会话缓存（StaticDnsRule 会话可复用连接） */
  private static rcpSessions: Map<string, rcp.Session> = new Map();
  /** 图片路由规则 -> rcp 会话缓存（suffix|ip 复用，DNS 配置挂请求级） */
  private static imageRcpSessions: Map<string, rcp.Session> = new Map();
  /** 动态 DNS 回调已打日志的主机（防刷屏） */
  private static dnsCbLogged: Set<string> = new Set();
  /** 插件访问 token → pid（loadPlugin 铸发；prefs 归属唯一凭证） */
  private static tokenToPid: Map<string, string> = JSRuntimeHub.initTokenMap();
  /** pid → 当前有效 token（invoke 附带鉴权；插件重载即换发） */
  private static pidToToken: Map<string, string> = new Map();

  /** '__global__' 固定映射：旧式全局 mochen 兜底引用，仅可访问空全局作用域 */
  private static initTokenMap(): Map<string, string> {
    const m: Map<string, string> = new Map();
    m.set('__global__', '__global__');
    return m;
  }

  /** 铸发随机 token（util 随机 UUID，128bit 熵） */
  private static mintToken(): string {
    return `t${util.generateRandomUUID()}`;
  }

  /** PluginManager.init 调用：注入 app 上下文（mochen.prefs 持久化用） */
  public static setAppContext(ctx: common.Context): void {
    JSRuntimeHub.appContext = ctx;
  }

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

  /** 把插件脚本注入沙箱（脚本内顶层定义 source 对象）。
   *  安全（v0.9.6）：铸发随机 token 随脚本下发——JS 侧闭包捕获后仅用于
   *  prefs 桥调用，桥层按 token 定插件归属；同 pid 重复装载换发新 token。 */
  public static async loadPlugin(pluginKey: string, code: string): Promise<void> {
    await JSRuntimeHub.waitWebReady();
    const token: string = JSRuntimeHub.mintToken();
    JSRuntimeHub.tokenToPid.set(token, pluginKey);
    JSRuntimeHub.pidToToken.set(pluginKey, token);
    DebugLogHub.log('I', 'plugin', `装载插件 ${pluginKey} (${code.length}B)`);
    const script: string =
      `__mohenHost.loadPlugin(${JSON.stringify(pluginKey)}, ${JSON.stringify(code)}, ${JSON.stringify(token)});`;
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
    /** callId 带随机后缀：防恶意插件枚举顺序 id 后伪造 onResult 污染调用结果 */
    const callId: string = `c${JSRuntimeHub.callSeq}_${util.generateRandomUUID().substring(0, 8)}`;
    /** 超时分级：重方法（列表/详情含逐页解析）放宽，轻调用默认 25s，避免卡 UI 转圈过久 */
    const timeoutMs: number = HEAVY_INVOKE_METHODS.indexOf(method) >= 0
      ? HEAVY_INVOKE_TIMEOUT_MS : INVOKE_TIMEOUT_MS;
    const resultPromise: Promise<string> = new Promise<string>(
      (resolve: (value: string) => void, reject: (err: Error) => void) => {
        const timer: number = setTimeout(() => {
          JSRuntimeHub.calls.delete(callId);
          DebugLogHub.log('E', 'invoke', `超时 ${pluginKey}.${method} (${timeoutMs}ms)`);
          reject(new Error(`调用超时: ${pluginKey}.${method}`));
        }, timeoutMs);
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
    /** invoke 附带该插件当前有效 token：JS 侧注册表若被恶意插件调包（loadPlugin
     *  伪造 pid 装入自己的实现），token 校验失败即拒绝调用——内容也无法伪造 */
    const token: string | undefined = JSRuntimeHub.pidToToken.get(pluginKey);
    const invokeToken: string = token !== undefined ? token : '';
    const script: string = `__mohenHost.invoke(${JSON.stringify(callId)}, ${JSON.stringify(pluginKey)}, ` +
      `${JSON.stringify(method)}, ${JSON.stringify(JSON.stringify(args))}, ${JSON.stringify(invokeToken)});`;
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
    try {
      await controller.runJavaScript(script);
    } catch (e) {
      const err = e as BusinessError;
      throw new Error(`脚本提交失败: ${err.message}`);
    }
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

  /** mochenBridge.httpGet/httpPost 入口（桥回调，仅 JSRuntimeHub 体系内使用） */
  public static onBridgeHttp(callId: string, method: string, url: string, body: string,
    headersJson: string, optsJson: string): void {
    JSRuntimeHub.execHttp(callId, method, url, body, headersJson, optsJson)
      .catch((e: BusinessError) => {
        hilog.error(0x0000, RT_TAG, `http 执行异常: ${e.message}`);
      });
  }

  /** mochenBridge.prefsGet 入口：token → pid 定归属（不信任 JS 传的任何插件标识），
   *  经 onHttpResult 通道回值；回传 await 串联，异常不外抛（桥回调不容 reject） */
  public static async onBridgePrefsGet(callId: string, token: string, key: string, defJson: string): Promise<void> {
    const ctx: common.Context | null = JSRuntimeHub.appContext;
    if (ctx === null) {
      await JSRuntimeHub.respondBridgeError(callId, '应用上下文未初始化');
      return;
    }
    const pid: string | undefined = JSRuntimeHub.tokenToPid.get(token);
    if (pid === undefined) {
      DebugLogHub.log('W', 'plugin', `prefsGet 拒绝：token 无效 (key=${key})`);
      await JSRuntimeHub.respondBridgeError(callId, 'unauthorized');
      return;
    }
    let def: PrefsValue = '';
    try {
      const parsed: Object = JSON.parse(defJson) as Object;
      if (typeof parsed === 'string' || typeof parsed === 'number' || typeof parsed === 'boolean') {
        def = parsed;
      }
    } catch (e) {
      def = '';
    }
    try {
      const value: PrefsValue = PluginPrefsStore.get(ctx, pid, key, def);
      await JSRuntimeHub.respondBridgeOk(callId, value);
    } catch (e) {
      const err = e as BusinessError;
      await JSRuntimeHub.respondBridgeError(callId, `偏好读取失败: ${err.message}`);
    }
  }

  /** mochenBridge.prefsSet 入口：token → pid 定归属后写插件偏好（透盘） */
  public static async onBridgePrefsSet(callId: string, token: string, key: string, valueJson: string): Promise<void> {
    const ctx: common.Context | null = JSRuntimeHub.appContext;
    if (ctx === null) {
      await JSRuntimeHub.respondBridgeError(callId, '应用上下文未初始化');
      return;
    }
    const pid: string | undefined = JSRuntimeHub.tokenToPid.get(token);
    if (pid === undefined) {
      DebugLogHub.log('W', 'plugin', `prefsSet 拒绝：token 无效 (key=${key})`);
      await JSRuntimeHub.respondBridgeError(callId, 'unauthorized');
      return;
    }
    try {
      const parsed: Object = JSON.parse(valueJson) as Object;
      if (typeof parsed !== 'string' && typeof parsed !== 'number' && typeof parsed !== 'boolean') {
        await JSRuntimeHub.respondBridgeError(callId, '偏好值类型不支持（仅 string/number/boolean）');
        return;
      }
      const value: PrefsValue = parsed;
      PluginPrefsStore.set(ctx, pid, key, value);
      await JSRuntimeHub.respondBridgeOk(callId, value);
    } catch (e) {
      const err = e as BusinessError;
      await JSRuntimeHub.respondBridgeError(callId, `偏好写入失败: ${err.message}`);
    }
  }

  /** 统一 HTTP 执行：解析 opts → 有 resolve 走 rcp 静态 DNS 通道，否则走 netstack */
  private static async execHttp(callId: string, method: string, url: string, body: string,
    headersJson: string, optsJson: string): Promise<void> {
    let headers: Record<string, string> = {};
    try {
      headers = JSON.parse(headersJson) as Record<string, string>;
    } catch (e) {
      await JSRuntimeHub.respondHttp(callId, JSON.stringify({ ok: false, error: '请求头解析失败' } as BridgeErrEnvelope));
      return;
    }
    let rule: HttpResolveRule | undefined = undefined;
    try {
      const opts: HttpCallOpts = JSON.parse(optsJson) as HttpCallOpts;
      const r: HttpResolveRule | undefined = opts.resolve;
      if (r !== undefined && typeof r.host === 'string' && r.host !== '' &&
        typeof r.ip === 'string' && r.ip !== '' &&
        typeof r.port === 'number' && r.port > 0 && r.port <= 65535) {
        rule = r;
      }
    } catch (e) {
      rule = undefined;
    }
    if (rule !== undefined) {
      await JSRuntimeHub.execHttpViaRcp(callId, method, url, body, headers, rule);
    } else {
      await JSRuntimeHub.execHttpViaNetstack(callId, method, url, body, headers);
    }
  }

  /** rcp 通道：StaticDnsRule 把域名固定解析到指定 IP（SNI/Host 仍为域名，证书校验正常） */
  private static async execHttpViaRcp(callId: string, method: string, url: string, body: string,
    headers: Record<string, string>, rule: HttpResolveRule): Promise<void> {
    const t0: number = Date.now();
    const session: rcp.Session = JSRuntimeHub.rcpSessionFor(rule);
    try {
      const rh: rcp.RequestHeaders = {};
      const keys: string[] = Object.keys(headers);
      for (const key of keys) {
        rh[key] = headers[key];
      }
      const httpMethod: rcp.HttpMethod = method === 'POST' ? 'POST' : 'GET';
      const content: rcp.RequestContent | undefined = method === 'POST' ? body : undefined;
      const request: rcp.Request = new rcp.Request(url, httpMethod, rh, content);
      const resp: rcp.Response = await session.fetch(request);
      const respBody: string = resp.toString() ?? '';
      DebugLogHub.log('D', 'http',
        `${method}[rcp ${rule.ip}] ${resp.statusCode} ${url} ${Date.now() - t0}ms ${respBody.length}B`);
      const data: HttpOkData = { status: resp.statusCode, body: respBody };
      const okEnv: BridgeOkEnvelope = { ok: true, data: data };
      await JSRuntimeHub.respondHttp(callId, JSON.stringify(okEnv));
    } catch (e) {
      const err = e as BusinessError;
      DebugLogHub.log('E', 'http',
        `${method}[rcp] 失败 ${url} ${Date.now() - t0}ms: ${err.code} ${err.message}`);
      const errEnv: BridgeErrEnvelope = {
        ok: false,
        error: `网络请求失败: ${err.code} ${err.message}`
      };
      await JSRuntimeHub.respondHttp(callId, JSON.stringify(errEnv));
    }
  }

  /** resolve 规则 -> rcp 会话（缓存复用；会话内连接池随规则生命周期存续） */
  private static rcpSessionFor(rule: HttpResolveRule): rcp.Session {
    const key: string = `${rule.host}|${rule.port}|${rule.ip}`;
    const cached: rcp.Session | undefined = JSRuntimeHub.rcpSessions.get(key);
    if (cached !== undefined) {
      return cached;
    }
    const dnsRule: rcp.StaticDnsRule = {
      host: rule.host,
      port: rule.port,
      ipAddresses: [rule.ip]
    };
    const dnsCfg: rcp.DnsConfiguration = { dnsRules: [dnsRule] };
    const transfer: rcp.TransferConfiguration = {
      timeout: { connectMs: HTTP_TIMEOUT_MS, transferMs: HTTP_TIMEOUT_MS }
    };
    const reqCfg: rcp.Configuration = { dns: dnsCfg, transfer: transfer };
    const sessionCfg: rcp.SessionConfiguration = { requestConfiguration: reqCfg };
    let session: rcp.Session;
    try {
      session = rcp.createSession(sessionCfg);
    } catch (e) {
      const err = e as BusinessError;
      throw new Error(`rcp 会话创建失败: ${err.message}`);
    }
    JSRuntimeHub.rcpSessions.set(key, session);
    DebugLogHub.log('I', 'http', `rcp 会话建立 ${key}`);
    return session;
  }

  /**
   * 图片专用 rcp 通道（v0.9.1 哔咔图片修复）：DynamicDnsRule 回调按 hostSuffix
   * 匹配返回分流 IP——重定向跨主机（storage-b → img.picacomic.com）也在同一
   * 分流 IP 上闭环，等价 .kt ChannelDns 的 endsWith(baseHost) 语义。
   * 返回响应体 ArrayBuffer（默认上限 50MB，图片远小于此）。
   */
  public static async fetchImageViaRcp(url: string, headers: Record<string, string>,
    rule: ImageResolveRule): Promise<ArrayBuffer> {
    const t0: number = Date.now();
    const session: rcp.Session = JSRuntimeHub.imageRcpSessionFor(rule);
    try {
      const rh: rcp.RequestHeaders = {};
      const keys: string[] = Object.keys(headers);
      for (const key of keys) {
        rh[key] = headers[key];
      }
      // DNS 规则挂在请求级（对齐官方文档示例）：会话级动态回调在部分版本不生效，
      // 回落系统 DNS（哔咔图片主机被污染 → 连接超时）。静态规则会话级有效（API 通道）。
      // autoRedirect 必须关闭：内部重定向请求不带请求级配置，重定向跳转（封面
      // imgproxy 301 跨主机 storage-b → img.picacomic.com）会回落污染 DNS——手动跟跳。
      const dnsCb: rcp.DynamicDnsRule = (host: string, port: number): rcp.IpAddress[] => {
        const hit: boolean = host.endsWith(rule.hostSuffix);
        if (hit && !JSRuntimeHub.dnsCbLogged.has(host)) {
          JSRuntimeHub.dnsCbLogged.add(host);
          DebugLogHub.log('I', 'http', `动态DNS命中 ${host} -> ${rule.ip}`);
        }
        return hit ? [rule.ip] : [];
      };
      let current: string = url;
      for (let hop: number = 0; hop <= IMG_MAX_REDIRECTS; hop++) {
        const request: rcp.Request = new rcp.Request(current, 'GET', rh, undefined);
        request.configuration = {
          dns: { dnsRules: dnsCb },
          transfer: {
            autoRedirect: false,
            timeout: { connectMs: HTTP_TIMEOUT_MS, transferMs: IMG_TRANSFER_TIMEOUT_MS }
          }
        };
        const resp: rcp.Response = await session.fetch(request);
        const sc: number = resp.statusCode;
        if (sc === 301 || sc === 302 || sc === 303 || sc === 307 || sc === 308) {
          const loc: string | undefined = resp.headers.location;
          const location: string = loc !== undefined ? loc : '';
          if (location === '') {
            throw new Error(`redirect ${sc} without location`);
          }
          current = location.indexOf('://') >= 0 ? location : JSRuntimeHub.resolveRelative(current, location);
          DebugLogHub.log('D', 'http', `img redirect ${sc} -> ${current.slice(0, 100)}`);
          continue;
        }
        if (sc < 200 || sc >= 300) {
          throw new Error(`HTTP ${sc}`);
        }
        const body: ArrayBuffer | undefined = resp.body;
        if (body === undefined) {
          throw new Error('empty body');
        }
        DebugLogHub.log('D', 'http',
          `GET[img-rcp ${rule.ip}] ${sc} ${url} ${Date.now() - t0}ms ${body.byteLength}B`);
        return body;
      }
      throw new Error('too many redirects');
    } catch (e) {
      const err = e as BusinessError;
      DebugLogHub.log('E', 'http',
        `GET[img-rcp] 失败 ${url} ${Date.now() - t0}ms: ${err.code} ${err.message}`);
      throw e instanceof Error ? e : new Error(`${err.code} ${err.message}`);
    }
  }

  /** 相对 Location 解析为绝对 URL（基址取每跳 current，非初始 url）：
   *  - 绝对 URL / 协议相对（//host/…）：原样 / 补协议
   *  - 根相对（/path）：scheme + host + location
   *  - 目录相对（path 或 ../path）：基于基址当前目录归并 ./ 与 ../ */
  private static resolveRelative(baseUrl: string, location: string): string {
    if (location.indexOf('://') >= 0) {
      return location;
    }
    if (location.startsWith('//')) {
      const schemeIdx: number = baseUrl.indexOf('://');
      const scheme: string = schemeIdx >= 0 ? baseUrl.substring(0, schemeIdx + 1) : 'https:';
      return `${scheme}${location}`;
    }
    const schemeIdx: number = baseUrl.indexOf('://');
    if (schemeIdx < 0) {
      return location;
    }
    const scheme: string = baseUrl.substring(0, schemeIdx + 3);
    const rest: string = baseUrl.substring(schemeIdx + 3);
    const slashIdx: number = rest.indexOf('/');
    const origin: string = slashIdx >= 0 ? rest.substring(0, slashIdx) : rest;
    const path: string = slashIdx >= 0 ? rest.substring(slashIdx) : '/';
    if (location.startsWith('/')) {
      return `${scheme}${origin}${location}`;
    }
    const baseDir: string = path.substring(0, path.lastIndexOf('/') + 1);
    const merged: string[] = [];
    const segs: string[] = `${baseDir}${location}`.split('/');
    for (const seg of segs) {
      if (seg === '' || seg === '.') {
        continue;
      }
      if (seg === '..') {
        merged.pop();
        continue;
      }
      merged.push(seg);
    }
    return `${scheme}${origin}/${merged.join('/')}`;
  }

  /** 图片路由规则 -> rcp 会话（suffix|ip 键缓存复用；DNS 配置挂在请求级） */
  private static imageRcpSessionFor(rule: ImageResolveRule): rcp.Session {
    const key: string = `${rule.hostSuffix}|${rule.ip}`;
    const cached: rcp.Session | undefined = JSRuntimeHub.imageRcpSessions.get(key);
    if (cached !== undefined) {
      return cached;
    }
    let session: rcp.Session;
    try {
      session = rcp.createSession();
    } catch (e) {
      const err = e as BusinessError;
      throw new Error(`图片 rcp 会话创建失败: ${err.message}`);
    }
    JSRuntimeHub.imageRcpSessions.set(key, session);
    DebugLogHub.log('I', 'http', `图片 rcp 会话建立 ${key}`);
    return session;
  }

  /** netstack 通道（默认）：cookie jar 采集回放 + CF 挑战 Web 导航回退（仅 GET） */
  private static async execHttpViaNetstack(callId: string, method: string, url: string, body: string,
    headers: Record<string, string>): Promise<void> {
    const t0: number = Date.now();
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
        method: method === 'POST' ? http.RequestMethod.POST : http.RequestMethod.GET,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: HTTP_TIMEOUT_MS,
        readTimeout: HTTP_TIMEOUT_MS,
        header: merged
      };
      if (method === 'POST') {
        options.extraData = body;
      }
      const resp: http.HttpResponse = await req.request(url, options);
      JSRuntimeHub.harvestCookies(host, resp.header);
      if (typeof resp.result === 'string') {
        let status: number = resp.responseCode;
        let respBody: string = resp.result;
        DebugLogHub.log('D', 'http', `${method} ${status} ${url} ${Date.now() - t0}ms ${respBody.length}B`);
        if (method === 'GET' && JSRuntimeHub.isChallengeBody(status, respBody)) {
          hilog.info(0x0000, RT_TAG, `cf challenge, fallback web nav: ${url}`);
          DebugLogHub.log('W', 'http', `CF 挑战，转 Web 导航: ${url}`);
          const navResult: WebNavResult = await WebNavChannel.fetchViaWeb(url, headers);
          if (navResult.ok) {
            JSRuntimeHub.mergeCookieHeader(host, navResult.cookies);
            status = 200;
            respBody = navResult.body;
            DebugLogHub.log('I', 'http', `Web 导航通过 ${url} ${respBody.length}B`);
          } else {
            DebugLogHub.log('W', 'http', `Web 导航失败 ${url}`);
          }
        }
        const data: HttpOkData = { status: status, body: respBody };
        const okEnv: BridgeOkEnvelope = { ok: true, data: data };
        await JSRuntimeHub.respondHttp(callId, JSON.stringify(okEnv));
      } else {
        const errEnv: BridgeErrEnvelope = { ok: false, error: '响应体非文本' };
        await JSRuntimeHub.respondHttp(callId, JSON.stringify(errEnv));
      }
    } catch (e) {
      const err = e as BusinessError;
      DebugLogHub.log('E', 'http', `${method} 失败 ${url} ${Date.now() - t0}ms: ${err.code} ${err.message}`);
      const errEnv: BridgeErrEnvelope = {
        ok: false,
        error: `网络请求失败: ${err.code} ${err.message}`
      };
      await JSRuntimeHub.respondHttp(callId, JSON.stringify(errEnv));
    } finally {
      req.destroy();
    }
  }

  /** 桥回传唯一出口（踩坑 #37：曾因三处各写注入脚本出现 mohen/mochen 笔误，
   *  现 __mohenHost 字符串全文件仅此一处） */
  private static async respondHttp(callId: string, payloadJson: string): Promise<void> {
    const script: string =
      `__mohenHost.onHttpResult(${JSON.stringify(callId)}, ${JSON.stringify(payloadJson)});`;
    try {
      await JSRuntimeHub.submit(script);
    } catch (e) {
      hilog.error(0x0000, RT_TAG, `http 结果回传失败: ${callId}`);
    }
  }

  /** 桥回传（成功）：data 为任意 JSON 值（http 结果对象 / prefs 原始值）。
   *  async 化：调用方 await 确保回传注入完成后才结束桥处理 */
  private static async respondBridgeOk(callId: string, value: Object | null): Promise<void> {
    const env: BridgeOkEnvelope = { ok: true, data: value };
    await JSRuntimeHub.respondHttp(callId, JSON.stringify(env));
  }

  /** 桥回传（失败） */
  private static async respondBridgeError(callId: string, message: string): Promise<void> {
    const env: BridgeErrEnvelope = { ok: false, error: message };
    await JSRuntimeHub.respondHttp(callId, JSON.stringify(env));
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
