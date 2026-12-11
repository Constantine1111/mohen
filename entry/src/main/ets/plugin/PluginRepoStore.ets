/**
 * 墨痕 Mohen - 插件仓库地址持久化（v0.7 插件仓库）
 * {filesDir}/plugin/repos.json = ["https://gitee.com/xxx/mohen-plugins/raw/master/", ...]
 * 仓库地址规则（见 PluginRepoService）：
 *   - 以 .json 结尾 → 视为 index.json 直链，插件文件按相对路径取其目录
 *   - 否则 → 追加 /index.json，插件文件相对该地址解析
 */

import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';

export class PluginRepoStore {
  private static pathOf(ctx: common.Context): string {
    const dir: string = `${ctx.filesDir}/plugin`;
    try {
      if (!fileIo.accessSync(dir)) {
        fileIo.mkdirSync(dir, true);
      }
    } catch (e) {
      // 目录已存在或创建失败由调用方读写兜底
    }
    return `${dir}/repos.json`;
  }

  /** 读取仓库地址列表；损坏/缺失返回空表（不抛错） */
  public static loadRepos(ctx: common.Context): string[] {
    const path: string = PluginRepoStore.pathOf(ctx);
    try {
      if (!fileIo.accessSync(path)) {
        return [];
      }
      const raw: string = fileIo.readTextSync(path);
      const arr: Object[] = JSON.parse(raw) as Object[];
      const out: string[] = [];
      if (!Array.isArray(arr)) {
        return [];
      }
      for (const item of arr) {
        if (typeof item === 'string' && item.trim() !== '') {
          out.push(item.trim());
        }
      }
      return out;
    } catch (e) {
      const err = e as BusinessError;
      console.error(`repos read failed: ${err.message}`);
      return [];
    }
  }

  public static saveRepos(ctx: common.Context, repos: string[]): void {
    const path: string = PluginRepoStore.pathOf(ctx);
    const raw: string = JSON.stringify(repos);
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
      console.error(`repos write failed: ${err.message}`);
    }
  }

  /** 添加仓库（规范化 + 去重），已存在返回 false */
  public static addRepo(ctx: common.Context, url: string): boolean {
    const normalized: string = url.trim();
    if (!normalized.startsWith('http://') && !normalized.startsWith('https://')) {
      throw new Error('地址需以 http(s):// 开头');
    }
    const repos: string[] = PluginRepoStore.loadRepos(ctx);
    if (repos.indexOf(normalized) >= 0) {
      return false;
    }
    repos.push(normalized);
    PluginRepoStore.saveRepos(ctx, repos);
    return true;
  }

  /** 删除仓库地址；不存在返回 false */
  public static removeRepo(ctx: common.Context, url: string): boolean {
    const repos: string[] = PluginRepoStore.loadRepos(ctx);
    const idx: number = repos.indexOf(url);
    if (idx < 0) {
      return false;
    }
    repos.splice(idx, 1);
    PluginRepoStore.saveRepos(ctx, repos);
    return true;
  }
}
