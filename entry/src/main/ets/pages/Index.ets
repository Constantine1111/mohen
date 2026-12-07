/**
 * 墨痕 Mohen - 主页面
 * Navigation + Tabs 四页布局：书架 / 探索 / 历史 / 我的。
 * 漫画详情页通过系统路由表 (router_map.json) 注册为 NavDestination。
 */

import { ImageFetcher } from '../common/ImageFetcher';
import { JSPluginHost } from '../plugin/JSPluginHost';
import { PluginManager } from '../plugin/PluginManager';
import { BrowsePage } from './BrowsePage';
import { HistoryPage } from './HistoryPage';
import { LibraryPage } from './LibraryPage';
import { SettingsPage } from './SettingsPage';

@Entry
@Component
struct Index {
  @Provide('navPathStack') navPathStack: NavPathStack = new NavPathStack();

  aboutToAppear(): void {
    const ctx = this.getUIContext().getHostContext();
    if (ctx !== undefined) {
      ImageFetcher.init(ctx.cacheDir);
      PluginManager.init(ctx);
    }
  }

  build() {
    Navigation(this.navPathStack) {
      Stack({ alignContent: Alignment.Bottom }) {
        JSPluginHost()
        Tabs({ barPosition: BarPosition.End }) {
          TabContent() {
            LibraryPage()
          }
          .tabBar('书架')

          TabContent() {
            BrowsePage()
          }
          .tabBar('探索')

          TabContent() {
            HistoryPage()
          }
          .tabBar('历史')

          TabContent() {
            SettingsPage()
          }
          .tabBar('我的')
        }
        .scrollable(true)
        .barMode(BarMode.Fixed)
      }
    }
    .mode(NavigationMode.Stack)
    .hideTitleBar(true)
    .backgroundColor($r('app.color.page_bg'))
  }
}
