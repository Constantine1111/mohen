/**
 * 墨痕 Mohen - 最近使用图源持久化（v0.9 Browse 重构）
 * 浏览 → 图源页「最近使用」分组的数据源。
 * 文件：{filesDir}/ui/recent_sources.json（源 id 有序数组，最新在前，上限 6）。
 * 内存缓存 + 写透盘；SourceBrowsePage 打开时 push 记录。
 */

import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';

/** 最近使用保留个数 */
const RECENT_MAX: number = 6;

export class RecentSourceStore {
  /** 进程内缓存（null = 未加载） */
  private static cache: number[] | null = null;

  private static pathOf(ctx: common.Context): string {
    const dir: string = `${ctx.filesDir}/ui`;
    try {
      if (!fileIo.accessSync(dir)) {
        fileIo.mkdirSync(dir, true);
      }
    } catch (e) {
      // 目录已存在或创建失败由调用方读写兜底
    }
    return `${dir}/recent_sources.json`;
  }

  /** 读最近使用源 id 列表（最新在前；文件缺失/损坏返回空） */
  public static load(ctx: common.Context): number[] {
    if (RecentSourceStore.cache !== null) {
      return RecentSourceStore.cache.slice();
    }
    const path: string = RecentSourceStore.pathOf(ctx);
    let ids: number[] = [];
    try {
      if (fileIo.accessSync(path)) {
        const raw: string = fileIo.readTextSync(path);
        const parsed: Object = JSON.parse(raw) as Object;
        if (Array.isArray(parsed)) {
          const arr: object[] = parsed as object[];
          for (const item of arr) {
            if (typeof item === 'number' && item > 0) {
              ids.push(item);
            }
          }
        }
      }
    } catch (e) {
      const err = e as BusinessError;
      console.error(`recent sources read failed: ${err.message}`);
      ids = [];
    }
    RecentSourceStore.cache = ids;
    return ids.slice();
  }

  /** 记录一次源访问（去重置顶、截断上限、透盘） */
  public static push(ctx: common.Context, id: number): void {
    const ids: number[] = RecentSourceStore.load(ctx).filter(
      (v: number): boolean => v !== id);
    ids.unshift(id);
    while (ids.length > RECENT_MAX) {
      ids.pop();
    }
    RecentSourceStore.cache = ids;
    const path: string = RecentSourceStore.pathOf(ctx);
    const raw: string = JSON.stringify(ids);
    try {
      const f: fileIo.File = fileIo.openSync(
        path, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(f.fd, raw);
      } finally {
        fileIo.closeSync(f);
      }
    } catch (e) {
      const err = e as BusinessError;
      console.error(`recent sources write failed: ${err.message}`);
    }
  }
}
