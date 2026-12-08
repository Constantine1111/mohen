/**
 * 墨痕 Mohen - JS 插件运行时宿主组件（v0.4）
 * 内含两个隐藏 Web：
 * 1. 沙箱 Web（1x1）：加载 rawfile plugin/runtime.html 作为 JS 沙箱
 * 2. 导航 Web（360x640 透明）：WebNavChannel 用真实导航过 Cloudflare
 *    Managed Challenge（挑战需要正常视口尺寸，故不用 1x1）
 * 由 Index 常驻挂载；桥对象与方法见 JSRuntimeHub。
 */

import { webview } from '@kit.ArkWeb';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { JSRuntimeHub } from './JSRuntimeHub';
import { WebNavChannel } from './WebNavChannel';

const HOST_TAG: string = 'MohenJSHost';

@Component
export struct JSPluginHost {
  controller: webview.WebviewController = new webview.WebviewController();
  navController: webview.WebviewController = new webview.WebviewController();

  build() {
    Stack() {
      Web({ src: 'about:blank', controller: this.navController })
        .javaScriptAccess(true)
        .onControllerAttached(() => {
          WebNavChannel.attachController(this.navController);
        })
        .onPageEnd(() => {
          WebNavChannel.onPageEnd();
        })
        .onErrorReceive((event) => {
          WebNavChannel.onErrorReceive(event.request.isMainFrame(),
            event.request.getRequestUrl(), event.error.getErrorCode());
        })
        .width(360)
        .height(640)
        .opacity(0)
        .hitTestBehavior(HitTestMode.None)
      Web({ src: $rawfile('plugin/runtime.html'), controller: this.controller })
        .javaScriptProxy({
          object: JSRuntimeHub.getBridge(),
          name: 'mohenBridge',
          methodList: ['httpGet', 'httpPost', 'prefsGet', 'prefsSet', 'onResult', 'log'],
          controller: this.controller
        })
        .onControllerAttached(() => {
          JSRuntimeHub.attachController(this.controller);
        })
        .onPageEnd(() => {
          JSRuntimeHub.markWebReady();
        })
        .onErrorReceive((event) => {
          hilog.warn(0x0000, HOST_TAG,
            `onErrorReceive: url=${event.request.getRequestUrl()} code=${event.error.getErrorCode()} info=${event.error.getErrorInfo()}`);
        })
        .width(1)
        .height(1)
        .opacity(0)
    }
    .width(1)
    .height(1)
  }
}
