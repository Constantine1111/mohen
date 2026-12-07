/**
 * 墨痕 Mohen - 图源注册中心
 * 对应 Mihon 的 ExtensionManager（大幅简化）：
 * v0.6 全源插件化后，源列表 = PluginManager 插件源（用户导入）。
 */

import { CatalogueSource } from './CatalogueSource';
import { PluginManager } from '../plugin/PluginManager';

export class SourceManager {
  private static sources: CatalogueSource[] | null = null;

  /**
   * v0.6 全源插件化：原生源（MangaDex/拷贝/漫画160）不再注册，
   * 源列表 = 插件源（用户导入）全部；原生实现保留在 source/ 下作参照。
   */
  public static getSources(): CatalogueSource[] {
    if (SourceManager.sources === null) {
      SourceManager.sources = [...PluginManager.getSources()];
    }
    return SourceManager.sources;
  }

  /** 插件导入/删除后调用：清缓存，下次 getSources 重建列表 */
  public static invalidate(): void {
    SourceManager.sources = null;
  }

  public static getSourceById(id: number): CatalogueSource | null {
    const found = SourceManager.getSources()
      .find((s: CatalogueSource): boolean => s.getId() === id);
    return found ?? null;
  }
}
