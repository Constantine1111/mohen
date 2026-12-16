/**
 * 墨痕 Mohen - 主页面
 * Navigation + 系统悬浮底部 TabBar 四页布局：书架 / 探索 / 历史 / 我的。
 * v0.12：底部导航迁系统悬浮页签栏（barFloatingStyle + 沉浸光感材质，
 *   交互形变 interactive + 点光源 lightEffect 跟随手指，API 26）。
 * 漫画详情页通过系统路由表 (router_map.json) 注册为 NavDestination。
 * v0.10.4：首启新手引导（OnboardingPage 全屏覆盖，AppFlagsStore 标记）。
 *   注：剪贴板自动检测需 ACL 受限权限 READ_PASTEBOARD（第三方不可用），
 *   改为 PluginRepoPage 粘贴控件（PasteButton 点击授权，系统合规路径）。
 */

import { uiMaterial } from '@kit.ArkUI';
import { ImageFetcher } from '../common/ImageFetcher';
import { DownloadManager } from '../common/DownloadManager';
import { JSPluginHost } from '../plugin/JSPluginHost';
import { PluginManager } from '../plugin/PluginManager';
import { LocalSource } from '../source/LocalSource';
import { SourceManager } from '../source/SourceManager';
import { WebDAVSource } from '../source/WebDAVSource';
import { WebDAVServer, WebDAVStore } from '../source/WebDAVStore';
import { pageGlowColors } from '../components/Glass';
import { LocalEventBus, EVENT_SWITCH_TAB, EVENT_SHOW_ONBOARDING, EVENT_APP_FOREGROUND } from '../common/EventBus';
import { AppFlagsStore } from '../common/AppFlagsStore';
import { AutoUpdateService } from '../common/AutoUpdateService';
import { BrowsePage } from './BrowsePage';
import { HistoryPage } from './HistoryPage';
import { LibraryPage } from './LibraryPage';
import { OnboardingPage } from './OnboardingPage';
import { SettingsPage } from './SettingsPage';

@Entry
@Component
struct Index {
  @Provide('navPathStack') navPathStack: NavPathStack = new NavPathStack();
  @State currentTab: number = 0;
  /** 首启引导全屏覆盖层（首启自动 / 设置页重看） */
  @State onboardingVisible: boolean = false;
  private tabsController: TabsController = new TabsController();
  /** 跨页请求切 tab（书架空态「去探索」直达浏览页） */
  private switchTabListener: () => void = (): void => {
    this.switchTab(1);
  };
  /** 设置页「关于」重看引导 */
  private showOnboardingListener: () => void = (): void => {
    this.onboardingVisible = true;
  };
  /** 回前台触发前台自动检查更新（v0.13） */
  private foregroundListener: () => void = (): void => {
    const ctx = this.getUIContext().getHostContext();
    if (ctx !== undefined) {
      AutoUpdateService.checkIfDue(ctx);
    }
  };

  aboutToAppear(): void {
    const ctx = this.getUIContext().getHostContext();
    if (ctx !== undefined) {
      ImageFetcher.init(ctx.cacheDir);
      DownloadManager.init(ctx);
      PluginManager.init(ctx);
      /** 本地源注册（v0.10 Phase C：固定 id 900001；rootDir 惰性取自 DownloadManager） */
      SourceManager.registerLocal(new LocalSource());
      /** WebDAV 源注册（v0.13：用户配置的 NAS/网盘） */
      const davServers: WebDAVServer[] = WebDAVStore.load(ctx);
      const davSources: WebDAVSource[] = davServers.map((s: WebDAVServer): WebDAVSource =>
        new WebDAVSource(s));
      SourceManager.setWebDavSources(davSources);
      /** 首启引导：未看过才全屏覆盖 */
      if (!AppFlagsStore.isFirstLaunchDone(ctx)) {
        this.onboardingVisible = true;
      }
      /** 冷启动兜底：onForeground 的广播可能早于本监听器注册，此处补一次（服务内节流去重） */
      AutoUpdateService.checkIfDue(ctx);
    }
    LocalEventBus.on(EVENT_SWITCH_TAB, this.switchTabListener);
    LocalEventBus.on(EVENT_SHOW_ONBOARDING, this.showOnboardingListener);
    LocalEventBus.on(EVENT_APP_FOREGROUND, this.foregroundListener);
  }

  aboutToDisappear(): void {
    LocalEventBus.off(EVENT_SWITCH_TAB, this.switchTabListener);
    LocalEventBus.off(EVENT_SHOW_ONBOARDING, this.showOnboardingListener);
    LocalEventBus.off(EVENT_APP_FOREGROUND, this.foregroundListener);
  }

  /** 引导结束（跳过 = 看完）：写标记即可；剪贴板检测由插件仓库页粘贴控件承担 */
  private onboardingFinish(): void {
    this.onboardingVisible = false;
    const ctx = this.getUIContext().getHostContext();
    if (ctx !== undefined) {
      AppFlagsStore.setFirstLaunchDone(ctx);
    }
  }

  private switchTab(index: number): void {
    if (this.currentTab === index) {
      return;
    }
    this.currentTab = index;
    this.tabsController.changeIndex(index);
  }

  build() {
    Stack() {
      Navigation(this.navPathStack) {
        Stack({ alignContent: Alignment.Bottom }) {
          JSPluginHost()
          Tabs({ controller: this.tabsController }) {
            TabContent() {
              LibraryPage()
            }
            .tabBar(this.dockTabBuilder('书架', 0))

            TabContent() {
              BrowsePage()
            }
            .tabBar(this.dockTabBuilder('探索', 1))

            TabContent() {
              HistoryPage()
            }
            .tabBar(this.dockTabBuilder('历史', 2))

            TabContent() {
              SettingsPage()
            }
            .tabBar(this.dockTabBuilder('我的', 3))
          }
          .width('100%')
          .height('100%')
          .scrollable(true)
          .barPosition(BarPosition.End)
          .barMode(BarMode.Fixed)
          .barHeight(56)
          /** 悬浮样式约束：barOverlap(true) 让页签栏悬浮于 TabContent 之上（官方 ui-design-hds-tabs-bar-floating） */
          .barOverlap(true)
          /** 系统悬浮页签栏 + 沉浸光感：交互形变（按压弹性膨胀）+ 点光源（流光跟随手指，泛 accent 蓝） */
          .barFloatingStyle({
            adaptToHandedness: true,
            systemMaterial: new uiMaterial.ImmersiveMaterial({
              style: uiMaterial.ImmersiveStyle.ULTRA_THIN,
              interactive: true,
              lightEffect: { color: $r('app.color.accent') }
            })
          })
          .onChange((index: number) => {
            this.currentTab = index;
          })
        }
      }
      .mode(NavigationMode.Stack)
      .hideTitleBar(true)
      .backgroundColor($r('app.color.page_bg'))
      .linearGradient({ angle: 180, colors: pageGlowColors() })

      if (this.onboardingVisible) {
        OnboardingPage({
          onFinish: (): void => {
            this.onboardingFinish();
          }
        })
      }
    }
    .width('100%')
    .height('100%')
  }

  /** 底部页签项：文字标签（选中 accent 加粗），材质与光效由页签栏统一承载 */
  @Builder
  dockTabBuilder(label: string, index: number) {
    Column() {
      Text(label)
        .fontSize(15)
        .fontWeight(this.currentTab === index ? FontWeight.Bold : FontWeight.Normal)
        .fontColor(this.currentTab === index
          ? $r('app.color.accent') : $r('app.color.text_secondary'))
        .animation({ duration: 200, curve: Curve.FastOutSlowIn })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
  }
}
