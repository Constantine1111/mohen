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
   * 本地源（v0.10 Phase C，固定 id 900001，不参与插件 id 高水位）。
   * 注册式注入而非直接 import：LocalSource 依赖 DownloadManager.getRootDir，
   * DownloadManager 又依赖 SourceManager——直接 import 会成环。
   */
  private static localSource: CatalogueSource | null = null;
  /** WebDAV 源（v0.13，用户配置的 NAS/网盘；每次配置变更整体替换） */
  private static webdavSources: CatalogueSource[] = [];

  /**
   * v0.6 全源插件化：原生源（MangaDex/拷贝/漫画160）不再注册，
   * 源列表 = 本地源（若注册）+ WebDAV 源 + 插件源（用户导入）。
   */
  public static getSources(): CatalogueSource[] {
    if (SourceManager.sources === null) {
      const list: CatalogueSource[] = [];
      if (SourceManager.localSource !== null) {
        list.push(SourceManager.localSource);
      }
      list.push(...SourceManager.webdavSources);
      SourceManager.sources = list.concat(PluginManager.getSources());
    }
    return SourceManager.sources;
  }

  /** 整体替换 WebDAV 源列表（配置增删改后调用，v0.13） */
  public static setWebDavSources(sources: CatalogueSource[]): void {
    SourceManager.webdavSources = sources;
    SourceManager.invalidate();
  }

  /** 注册本地源（Index 初始化时调用一次；重复调用覆盖旧实例并失效缓存） */
  public static registerLocal(src: CatalogueSource): void {
    SourceManager.localSource = src;
    SourceManager.invalidate();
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
