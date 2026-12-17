/**
 * 墨痕 Mohen - 轻量事件总线
 * 用于跨页面通知（如：详情页收藏变更 -> 书架页刷新）。
 * V1 状态管理下 @State 无法跨树自动同步，用此中心解耦。
 */

export const EVENT_LIBRARY_CHANGED: string = 'library_changed';
export const EVENT_HISTORY_CHANGED: string = 'history_changed';
export const EVENT_CATEGORY_CHANGED: string = 'category_changed';
export const EVENT_SOURCE_CHANGED: string = 'source_changed';
export const EVENT_DOWNLOAD_CHANGED: string = 'download_changed';
export const EVENT_DEBUG_LOG: string = 'debug_log';
/** 请求主框架切换 Dock tab（如书架空态「去探索」直达浏览页） */
export const EVENT_SWITCH_TAB: string = 'switch_tab';
/** 请求主框架打开新手引导（设置页「关于」重看入口） */
export const EVENT_SHOW_ONBOARDING: string = 'show_onboarding';
/** App 回到前台（EntryAbility.onForeground 广播；前台自动检查更新等订阅） */
export const EVENT_APP_FOREGROUND: string = 'app_foreground';
/** 无痕浏览开关变更（阅读器快捷开关 → 设置页同步） */
export const EVENT_INCOGNITO_CHANGED: string = 'incognito_changed';

export class LocalEventBus {
  private static listeners: Map<string, Array<() => void>> =
    new Map<string, Array<() => void>>();

  static on(event: string, listener: () => void): void {
    const arr: Array<() => void> | undefined = LocalEventBus.listeners.get(event);
    if (arr === undefined) {
      LocalEventBus.listeners.set(event, [listener]);
    } else {
      arr.push(listener);
    }
  }

  static off(event: string, listener: () => void): void {
    const arr: Array<() => void> | undefined = LocalEventBus.listeners.get(event);
    if (arr === undefined) {
      return;
    }
    const idx: number = arr.indexOf(listener);
    if (idx >= 0) {
      arr.splice(idx, 1);
    }
  }

  static emit(event: string): void {
    const arr: Array<() => void> | undefined = LocalEventBus.listeners.get(event);
    if (arr === undefined) {
      return;
    }
    const snapshot: Array<() => void> = arr.slice();
    for (const listener of snapshot) {
      listener();
    }
  }
}
