/**
 * 墨痕 Mohen - 应用级布尔标记持久化（v0.10.4 首启引导）
 * {filesDir}/app_flags.json = {"firstLaunchDone": true}
 * 项目无 Preferences 依赖，沿用 fileIo JSON 模式（与 PluginRepoStore 一致）。
 */

import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';

export class AppFlagsStore {
  private static pathOf(ctx: common.Context): string {
    return `${ctx.filesDir}/app_flags.json`;
  }

  /** 首启引导是否已看过（跳过 = 看完 = true）；文件缺失/损坏一律 false（重看无害） */
  public static isFirstLaunchDone(ctx: common.Context): boolean {
    const path: string = AppFlagsStore.pathOf(ctx);
    try {
      if (!fileIo.accessSync(path)) {
        return false;
      }
      const raw: string = fileIo.readTextSync(path);
      const doc: Record<string, Object> = JSON.parse(raw) as Record<string, Object>;
      return doc['firstLaunchDone'] === true;
    } catch (e) {
      return false;
    }
  }

  public static setFirstLaunchDone(ctx: common.Context): void {
    const path: string = AppFlagsStore.pathOf(ctx);
    const doc: Record<string, boolean> = { 'firstLaunchDone': true };
    try {
      const f: fileIo.File = fileIo.openSync(
        path, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(f.fd, JSON.stringify(doc));
      } finally {
        fileIo.closeSync(f);
      }
    } catch (e) {
      // 写失败不致命：下次首启重看引导，无害
    }
  }
}
