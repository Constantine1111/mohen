/**
 * 墨痕 Mohen - 导入插件持久化（v0.6 插件导入）
 * 目录布局：{filesDir}/plugin/
 *   - registry.json：导入记录 [{ file, id, name }]
 *   - id_high_water.json：已分配导入 id 高水位（v0.9.8）
 *   - {id}_{fileName}.js：插件脚本本体
 * 均为文本 JSON/JS，写入原子性靠先写后删（导入失败不留垃圾文件）。
 */

import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';

/** 一条导入记录（registry.json 元素） */
export class ImportedPluginRecord {
  public file: string = '';
  public id: number = 0;
  public name: string = '';
  /** 来源仓库地址（本地导入为 ''） */
  public repoUrl: string = '';
  /** 仓库内插件 id（本地导入为 ''） */
  public repoId: string = '';
  /** 仓库插件版本（本地导入为 0，用于更新检测） */
  public version: number = 0;
  /** 插件自述 meta.id（沙箱校验解析所得；跨仓改名时的认领凭证，缺失为 ''） */
  public metaId: string = '';

  constructor(file: string, id: number, name: string,
    repoUrl: string = '', repoId: string = '', version: number = 0, metaId: string = '') {
    this.file = file;
    this.id = id;
    this.name = name;
    this.repoUrl = repoUrl;
    this.repoId = repoId;
    this.version = version;
    this.metaId = metaId;
  }
}

/** id_high_water.json 的载体（仅为给 JSON.stringify 提供显式类型） */
class IdHighWaterFile {
  value: number = 0;
}

export class ImportedPluginStore {
  /** 插件目录（不存在则创建） */
  private static pluginDir(ctx: common.Context): string {
    const dir: string = `${ctx.filesDir}/plugin`;
    try {
      if (!fileIo.accessSync(dir)) {
        fileIo.mkdirSync(dir, true);
      }
    } catch (e) {
      // 目录已存在或创建失败由调用方读写兜底
    }
    return dir;
  }

  private static registryPath(ctx: common.Context): string {
    return `${ImportedPluginStore.pluginDir(ctx)}/registry.json`;
  }

  private static highWaterPath(ctx: common.Context): string {
    return `${ImportedPluginStore.pluginDir(ctx)}/id_high_water.json`;
  }

  /**
   * 已分配导入 id 高水位（v0.9.8）：删除插件只摘记录、绝不回退水位，
   * 防止「删掉最大 id 插件后新导入拿到复用 id」把旧插件遗留的
   * 收藏/进度（manga.source_id = 旧 id）串到新插件上（ADR-11 根因）。
   * 文件缺失/损坏返回 0（nextImportedId 会用 registry/适配器现存 id 兜底）。
   */
  public static loadIdHighWater(ctx: common.Context): number {
    const path: string = ImportedPluginStore.highWaterPath(ctx);
    try {
      if (!fileIo.accessSync(path)) {
        return 0;
      }
      const raw: string = fileIo.readTextSync(path);
      const obj: Record<string, Object> = JSON.parse(raw) as Record<string, Object>;
      const v: Object | undefined = obj['value'];
      return typeof v === 'number' ? v : 0;
    } catch (e) {
      return 0;
    }
  }

  /** 持久化高水位（分配即写入；写失败抛错由调用方处理） */
  public static saveIdHighWater(ctx: common.Context, value: number): void {
    const path: string = ImportedPluginStore.highWaterPath(ctx);
    const obj: IdHighWaterFile = new IdHighWaterFile();
    obj.value = value;
    const raw: string = JSON.stringify(obj);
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
      throw new Error(`高水位写入失败: ${err.message}`);
    }
  }

  /** 读取导入记录；损坏/缺失返回空表（不抛错，应用可启动） */
  public static loadRecords(ctx: common.Context): ImportedPluginRecord[] {
    const path: string = ImportedPluginStore.registryPath(ctx);
    try {
      if (!fileIo.accessSync(path)) {
        return [];
      }
      const raw: string = fileIo.readTextSync(path);
      const arr: object[] = JSON.parse(raw) as object[];
      const out: ImportedPluginRecord[] = [];
      if (!Array.isArray(arr)) {
        return [];
      }
      for (const item of arr) {
        const rec: Record<string, Object> = item as Record<string, Object>;
        const file: Object | undefined = rec['file'];
        const id: Object | undefined = rec['id'];
        const name: Object | undefined = rec['name'];
        if (typeof file === 'string' && file !== '' &&
          typeof id === 'number' && typeof name === 'string' && name !== '') {
          const repoUrl: Object | undefined = rec['repoUrl'];
          const repoId: Object | undefined = rec['repoId'];
          const version: Object | undefined = rec['version'];
          const metaId: Object | undefined = rec['metaId'];
          out.push(new ImportedPluginRecord(file, id, name,
            typeof repoUrl === 'string' ? repoUrl : '',
            typeof repoId === 'string' ? repoId : '',
            typeof version === 'number' ? version : 0,
            typeof metaId === 'string' ? metaId : ''));
        }
      }
      return out;
    } catch (e) {
      const err = e as BusinessError;
      console.error(`registry read failed: ${err.message}`);
      return [];
    }
  }

  /** 全量写回导入记录 */
  public static saveRecords(ctx: common.Context, records: ImportedPluginRecord[]): void {
    const path: string = ImportedPluginStore.registryPath(ctx);
    const raw: string = JSON.stringify(records);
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
      throw new Error(`导入记录写入失败: ${err.message}`);
    }
  }

  /** 写入插件脚本，返回存储文件名 */
  public static writeCode(ctx: common.Context, id: number, fileName: string, code: string): string {
    const dir: string = ImportedPluginStore.pluginDir(ctx);
    const safe: string = ImportedPluginStore.sanitizeName(fileName);
    const stored: string = `${id}_${safe}`;
    const path: string = `${dir}/${stored}`;
    try {
      const f: fileIo.File = fileIo.openSync(
        path, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(f.fd, code);
      } finally {
        fileIo.closeSync(f);
      }
    } catch (e) {
      const err = e as BusinessError;
      throw new Error(`插件脚本写入失败: ${err.message}`);
    }
    return stored;
  }

  /** 读取插件脚本内容 */
  public static readCode(ctx: common.Context, file: string): string {
    const path: string = `${ImportedPluginStore.pluginDir(ctx)}/${file}`;
    try {
      return fileIo.readTextSync(path);
    } catch (e) {
      const err = e as BusinessError;
      throw new Error(`插件脚本读取失败: ${err.message}`);
    }
  }

  /** 删除插件脚本文件（不存在则忽略） */
  public static deleteCode(ctx: common.Context, file: string): void {
    const path: string = `${ImportedPluginStore.pluginDir(ctx)}/${file}`;
    try {
      if (fileIo.accessSync(path)) {
        fileIo.unlinkSync(path);
      }
    } catch (e) {
      const err = e as BusinessError;
      console.error(`delete plugin code failed: ${err.message}`);
    }
  }

  /** 经 picker URI 读取文本（fd 方式，兼容 docs URI） */
  public static readTextFromUri(uri: string): string {
    try {
      const f: fileIo.File = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
      try {
        const stat: fileIo.Stat = fileIo.statSync(f.fd);
        const buf: ArrayBuffer = new ArrayBuffer(stat.size);
        fileIo.readSync(f.fd, buf);
        return util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(buf));
      } finally {
        try {
          fileIo.closeSync(f);
        } catch (e) {
          // close 失败无需恢复（fd 随进程释放）
        }
      }
    } catch (e) {
      const err = e as BusinessError;
      throw new Error(`读取插件文件失败: ${err.message}`);
    }
  }

  /** 文件名清洗：去路径、留安全字符、保证 .js 后缀 */
  private static sanitizeName(name: string): string {
    let base: string = name;
    const slash: number = Math.max(base.lastIndexOf('/'), base.lastIndexOf('\\'));
    if (slash >= 0) {
      base = base.substring(slash + 1);
    }
    base = base.replace(/[^0-9a-zA-Z._-]/g, '_');
    if (base.length > 60) {
      base = base.substring(base.length - 60);
    }
    if (!base.endsWith('.js')) {
      base = `${base}.js`;
    }
    if (base === '.js') {
      base = 'plugin.js';
    }
    return base;
  }
}
