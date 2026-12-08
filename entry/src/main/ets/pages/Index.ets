/**
 * 墨痕 Mohen - 主页面
 * Navigation + 自定义悬浮玻璃 Dock 四页布局：书架 / 探索 / 历史 / 我的。
 * 鸿蒙风格：底部 Dock 悬浮透明化（磨砂+发丝边框），页面背景三段式光感渐变。
 * 漫画详情页通过系统路由表 (router_map.json) 注册为 NavDestination。
 */

import { ImageFetcher } from '../common/ImageFetcher';
import { JSPluginHost } from '../plugin/JSPluginHost';
import { PluginManager } from '../plugin/PluginManager';
import { pageGlowColors } from '../components/Glass';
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

  aboutToAppear(): void {
    const ctx = this.getUIContext().getHostContext();
    if (ctx !== undefined) {
      ImageFetcher.init(ctx.cacheDir);
      PluginManager.init(ctx);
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

  /** 悬浮玻璃 Dock：磨砂半透明 + 发丝边框 + 悬浮投影，鸿蒙胶囊造型 */
  @Builder
  dockBuilder() {
    Row() {
      ForEach(this.dockItems, (item: DockItem) => {
        Column() {
          Text(item.label)
            .fontSize(15)
            .fontWeight(this.currentTab === item.index ? FontWeight.Bold : FontWeight.Normal)
            .fontColor(this.currentTab === item.index ? $r('app.color.accent') : $r('app.color.text_secondary'))
        }
        .layoutWeight(1)
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .onClick(() => {
          this.switchTab(item.index);
        })
      }, (item: DockItem) => `dock-${item.label}`)
    }
    .height(52)
    .margin({ left: 28, right: 28, bottom: 12 })
    .padding({ left: 8, right: 8 })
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
