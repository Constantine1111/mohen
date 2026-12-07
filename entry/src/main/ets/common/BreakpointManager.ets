/**
 * BreakpointManager — 全局窗口断点管理（多设备适配 v0.8 基础设施）
 *
 * 断点定义（HarmonyOS 官方推荐档位）：
 *   sm: width < 600vp   手机竖屏
 *   md: 600vp <= width < 840vp   折叠屏展开 / 平板竖屏 / 手机横屏
 *   lg: width >= 840vp   平板横屏 / PC 自由窗口
 *
 * 实现：UIContext.getMediaQuery().matchMediaSync 媒体查询（min-width），
 * 监听分屏/横竖屏/折叠/PC 窗口拖拽等一切窗口尺寸变化。
 * 注意：mediaquery 依赖 UI 上下文，不可在 UIAbility 生命周期调用——
 * 因此本管理器为懒初始化单例，首个组件在 aboutToAppear 里传入 UIContext 启动。
 *
 * 用法（组件内）：
 *   aboutToAppear: BreakpointManager.get(this.getUIContext()).register(this.bpListener)
 *   aboutToDisappear: ...unregister(this.bpListener)
 *   listener 内根据 bp 更新 @State（columnsTemplate / 宽度百分比等）
 */

import { mediaquery } from '@kit.ArkUI';

export type AppBreakpoint = 'sm' | 'md' | 'lg';

export type BreakpointListener = (bp: AppBreakpoint) => void;

export class BreakpointManager {
  private static instance: BreakpointManager | null = null;

  private mdListener: mediaquery.MediaQueryListener | null = null;
  private lgListener: mediaquery.MediaQueryListener | null = null;
  private isMd: boolean = false;
  private isLg: boolean = false;
  private listeners: BreakpointListener[] = [];

  static get(ui: UIContext): BreakpointManager {
    if (BreakpointManager.instance === null) {
      BreakpointManager.instance = new BreakpointManager();
      BreakpointManager.instance.start(ui);
    }
    return BreakpointManager.instance;
  }

  private start(ui: UIContext): void {
    const md: mediaquery.MediaQueryListener = ui.getMediaQuery().matchMediaSync('(min-width: 600vp)');
    const lg: mediaquery.MediaQueryListener = ui.getMediaQuery().matchMediaSync('(min-width: 840vp)');
    this.mdListener = md;
    this.lgListener = lg;
    this.isMd = md.matches;
    this.isLg = lg.matches;
    md.on('change', (result: mediaquery.MediaQueryResult) => {
      this.isMd = result.matches;
      this.fire();
    });
    lg.on('change', (result: mediaquery.MediaQueryResult) => {
      this.isLg = result.matches;
      this.fire();
    });
  }

  current(): AppBreakpoint {
    if (this.isLg) {
      return 'lg';
    }
    return this.isMd ? 'md' : 'sm';
  }

  /** 网格列数映射（sm/md/lg 三档），如 columnsFor(3, 6, 8) */
  columnsFor(sm: number, md: number, lg: number): string {
    const bp: AppBreakpoint = this.current();
    const n: number = bp === 'lg' ? lg : (bp === 'md' ? md : sm);
    let tpl: string[] = [];
    for (let i = 0; i < n; i++) {
      tpl.push('1fr');
    }
    return tpl.join(' ');
  }

  /** 阅读器内容宽度：sm 全宽，md/lg 限宽居中（长条漫在大屏拉满不可读） */
  readerWidth(): string {
    const bp: AppBreakpoint = this.current();
    if (bp === 'lg') {
      return '56%';
    }
    return bp === 'md' ? '70%' : '100%';
  }

  register(listener: BreakpointListener): void {
    this.listeners.push(listener);
    listener(this.current());
  }

  unregister(listener: BreakpointListener): void {
    this.listeners = this.listeners.filter((x: BreakpointListener) => x !== listener);
  }

  private fire(): void {
    const bp: AppBreakpoint = this.current();
    for (const l of this.listeners) {
      l(bp);
    }
  }
}
