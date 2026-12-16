/**
 * 墨痕 Mohen - 前台自动检查更新（v0.13）
 * 设计取舍见 DEVLOG：WorkScheduler 扩展进程无 WebView 沙箱，插件源无法在
 * 真后台执行；因此采用「前台触发 + 周期节流」——App 冷启动/回前台时判断
 * 距上次检查是否超过设定间隔，是则静默跑一次 LibraryUpdateService。
 * - 配置 {filesDir}/auto_update.json = { enabled, intervalHours, lastCheckAt }
 * - 默认关闭（用户显式开启），间隔默认 12 小时
 * - 检查在后台 Promise 进行，不阻塞 UI；有新章经未读角标被动呈现（不弹窗打扰）
 */

import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { LibraryUpdateService, LibraryUpdateSummary } from './LibraryUpdateService';

const TAG: string = 'MohenAutoUpd';
/** 一小时毫秒数 */
const HOUR_MS: number = 60 * 60 * 1000;

/** 自动更新配置（持久化载体） */
export class AutoUpdateConfig {
  enabled: boolean = false;
  intervalHours: number = 12;
  lastCheckAt: number = 0;

  constructor(enabled: boolean = false, intervalHours: number = 12, lastCheckAt: number = 0) {
    this.enabled = enabled;
    this.intervalHours = intervalHours;
    this.lastCheckAt = lastCheckAt;
  }
}

export class AutoUpdateService {
  private static pathOf(ctx: common.Context): string {
    return `${ctx.filesDir}/auto_update.json`;
  }

  /** 读配置；文件缺失/损坏返回默认值（关闭） */
  public static load(ctx: common.Context): AutoUpdateConfig {
    const path: string = AutoUpdateService.pathOf(ctx);
    try {
      if (!fileIo.accessSync(path)) {
        return new AutoUpdateConfig();
      }
      const doc: Record<string, Object> = JSON.parse(fileIo.readTextSync(path)) as Record<string, Object>;
      const enabled: boolean = doc['enabled'] === true;
      const ivRaw: Object | undefined = doc['intervalHours'];
      const lastRaw: Object | undefined = doc['lastCheckAt'];
      const intervalHours: number = typeof ivRaw === 'number' && ivRaw > 0 ? ivRaw : 12;
      const lastCheckAt: number = typeof lastRaw === 'number' ? lastRaw : 0;
      return new AutoUpdateConfig(enabled, intervalHours, lastCheckAt);
    } catch (e) {
      return new AutoUpdateConfig();
    }
  }

  public static save(ctx: common.Context, config: AutoUpdateConfig): void {
    const path: string = AutoUpdateService.pathOf(ctx);
    try {
      const f: fileIo.File = fileIo.openSync(
        path, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(f.fd, JSON.stringify(config));
      } finally {
        fileIo.closeSync(f);
      }
    } catch (e) {
      hilog.warn(0x0000, TAG, `save failed: ${(e as BusinessError).message}`);
    }
  }

  /** 记录一次检查完成的时间戳（自动检查与手动检查共用，避免重复触发） */
  public static markChecked(ctx: common.Context): void {
    const config: AutoUpdateConfig = AutoUpdateService.load(ctx);
    config.lastCheckAt = Date.now();
    AutoUpdateService.save(ctx, config);
  }

  /**
   * 前台触发入口：仅在「已开启 + 距上次检查超过间隔」时执行。
   * 静默执行（无 toast），结果仅经未读角标体现；失败不打扰用户。
   */
  public static checkIfDue(ctx: common.Context): void {
    const config: AutoUpdateConfig = AutoUpdateService.load(ctx);
    if (!config.enabled) {
      return;
    }
    if (config.lastCheckAt > 0 &&
      Date.now() - config.lastCheckAt < config.intervalHours * HOUR_MS) {
      return;
    }
    hilog.info(0x0000, TAG, `due: interval=${config.intervalHours}h, last=${config.lastCheckAt}`);
    /** 先写时间再检查：即使检查中途退出，下次启动也不会连续重试 */
    AutoUpdateService.markChecked(ctx);
    LibraryUpdateService.updateLibrary((): void => {
      // 前台静默检查不驱动进度 UI
    })
      .then((summary: LibraryUpdateSummary): void => {
        hilog.info(0x0000, TAG,
          `done: checked=${summary.checked} updated=${summary.updated} failed=${summary.failed}`);
      })
      .catch((e: BusinessError): void => {
        hilog.warn(0x0000, TAG, `check failed: ${e.message}`);
      });
  }
}
