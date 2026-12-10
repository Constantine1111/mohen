/**
 * 墨痕 Mohen - 主页面
 * Navigation + 自定义悬浮玻璃 Dock 四页布局：书架 / 探索 / 历史 / 我的。
 * 鸿蒙风格：底部 Dock 悬浮透明化（磨砂+发丝边框），页面背景三段式光感渐变。
 * Dock 选中指示器胶囊随 tab 滑动（Friction 曲线），点击/左右滑均联动。
 * 漫画详情页通过系统路由表 (router_map.json) 注册为 NavDestination。
 */

import { ImageFetcher } from '../common/ImageFetcher';
import { DownloadManager } from '../common/DownloadManager';
import { JSPluginHost } from '../plugin/JSPluginHost';
import { PluginManager } from '../plugin/PluginManager';
import { LocalSource } from '../source/LocalSource';
import { SourceManager } from '../source/SourceManager';
import { pageGlowColors } from '../components/Glass';
import { LocalEventBus, EVENT_SWITCH_TAB } from '../common/EventBus';
import { BrowsePage } from './BrowsePage';
import { HistoryPage } from './HistoryPage';
import { LibraryPage } from './LibraryPage';
import { SettingsPage } from './SettingsPage';

interface DockItem {
  index: number;
  label: string;
}

@Entry
@Component
struct Index {
  @Provide('navPathStack') navPathStack: NavPathStack = new NavPathStack();
  @State currentTab: number = 0;
  private tabsController: TabsController = new TabsController();
  private dockItems: DockItem[] = [
    { index: 0, label: '书架' },
    { index: 1, label: '探索' },
    { index: 2, label: '历史' },
    { index: 3, label: '我的' }
  ];
  /** 跨页请求切 tab（书架空态「去探索」直达浏览页） */
  private switchTabListener: () => void = (): void => {
    this.switchTab(1);
  };

  aboutToAppear(): void {
    const ctx = this.getUIContext().getHostContext();
    if (ctx !== undefined) {
      ImageFetcher.init(ctx.cacheDir);
      DownloadManager.init(ctx);
      PluginManager.init(ctx);
      /** 本地源注册（v0.10 Phase C：固定 id 900001；rootDir 惰性取自 DownloadManager） */
      SourceManager.registerLocal(new LocalSource());
    }
    LocalEventBus.on(EVENT_SWITCH_TAB, this.switchTabListener);
  }

  aboutToDisappear(): void {
    LocalEventBus.off(EVENT_SWITCH_TAB, this.switchTabListener);
  }

  private switchTab(index: number): void {
    if (this.currentTab === index) {
      return;
    }
    this.currentTab = index;
    this.tabsController.changeIndex(index);
  }

  build() {
    Navigation(this.navPathStack) {
      Stack({ alignContent: Alignment.Bottom }) {
        JSPluginHost()
        Column() {
          Tabs({ controller: this.tabsController }) {
            TabContent() {
              LibraryPage()
            }
            TabContent() {
              BrowsePage()
            }
            TabContent() {
              HistoryPage()
            }
            TabContent() {
              SettingsPage()
            }
          }
          .scrollable(true)
          .barHeight(0)
          .layoutWeight(1)
          .onChange((index: number) => {
            this.currentTab = index;
          })

          this.dockBuilder()
        }
        .width('100%')
        .height('100%')
      }
    }
    .mode(NavigationMode.Stack)
    .hideTitleBar(true)
    .backgroundColor($r('app.color.page_bg'))
    .linearGradient({ angle: 180, colors: pageGlowColors() })
  }

  /** 悬浮玻璃 Dock：磨砂半透明 + 发丝边框 + 悬浮投影，鸿蒙胶囊造型；
   * 选中项背后有 accent_soft 胶囊指示器，随 tab 平滑滑动 */
  @Builder
  dockBuilder() {
    Stack({ alignContent: Alignment.Center }) {
      /** 指示器层：胶囊随 currentTab 滑动（与 items 行同 padding，宽度精确对齐每等分） */
      Row() {
        Column()
          .width('25%')
          .height(36)
          .borderRadius(18)
          .backgroundColor($r('app.color.accent_soft'))
          .translate({ x: `${this.currentTab * 100}%` })
          .animation({ duration: 260, curve: Curve.Friction })
      }
      .width('100%')
      .height('100%')
      .padding({ left: 8, right: 8 })

      Row() {
        ForEach(this.dockItems, (item: DockItem) => {
          Column() {
            Text(item.label)
              .fontSize(15)
              .fontWeight(this.currentTab === item.index ? FontWeight.Bold : FontWeight.Normal)
              .fontColor(this.currentTab === item.index
                ? $r('app.color.accent') : $r('app.color.text_secondary'))
              .animation({ duration: 200, curve: Curve.FastOutSlowIn })
          }
          .layoutWeight(1)
          .height('100%')
          .justifyContent(FlexAlign.Center)
          .onClick(() => {
            this.switchTab(item.index);
          })
        }, (item: DockItem) => `dock-${item.label}`)
      }
      .width('100%')
      .height('100%')
      .padding({ left: 8, right: 8 })
    }
    .height(52)
    .margin({ left: 28, right: 28, bottom: 12 })
    .padding({ left: 0, right: 0 })
    .backgroundColor($r('app.color.surface_translucent'))
    .backgroundBlurStyle(BlurStyle.COMPONENT_THICK)
    .borderRadius(28)
    .border({ width: 0.5, color: $r('app.color.surface_border') })
    .shadow({
      radius: 24,
      color: $r('app.color.shadow_soft'),
      offsetX: 0,
      offsetY: 8
    })
  }
}
