/**
 * 墨痕 Mohen - 插件偏好设置持久化（v0.8）
 * 目录布局：{filesDir}/plugin/prefs/{pluginKey}.json
 * pluginKey 即沙箱装载键（如 p100201），值类型限 string/number/boolean。
 * 内存缓存 + 写透盘；「源设置」UI 与沙箱 mochen.prefs 共用同一份数据，
 * UI 保存后插件下一次 mochen.prefs.get 立即可见（读走内存缓存）。
 */

import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';

/** 偏好值类型（JSON 可序列化的原始类型） */
export type PrefsValue = string | number | boolean;

export class PluginPrefsStore {
  /** pluginKey -> 偏好表（进程内缓存，读不落盘、写透盘） */
  private static cache: Map<string, Record<string, PrefsValue>> = new Map();

  private static prefsDir(ctx: common.Context): string {
    const dir: string = `${ctx.filesDir}/plugin/prefs`;
    try {
      if (!fileIo.accessSync(dir)) {
        fileIo.mkdirSync(dir, true);
      }
    } catch (e) {
      // 目录已存在或创建失败由调用方读写兜底
    }
    return dir;
  }

  /** 键名清洗：只留安全字符，防路径穿越 */
  private static sanitizeKey(pluginKey: string): string {
    const safe: string = pluginKey.replace(/[^0-9a-zA-Z._-]/g, '_');
    return safe === '' ? '_blank' : safe;
  }

  private static pathOf(ctx: common.Context, pluginKey: string): string {
    return `${PluginPrefsStore.prefsDir(ctx)}/${PluginPrefsStore.sanitizeKey(pluginKey)}.json`;
  }

  /** 读取插件偏好表（进缓存；文件缺失/损坏返回空表） */
  private static load(ctx: common.Context, pluginKey: string): Record<string, PrefsValue> {
    const cached: Record<string, PrefsValue> | undefined = PluginPrefsStore.cache.get(pluginKey);
    if (cached !== undefined) {
      return cached;
    }
    const path: string = PluginPrefsStore.pathOf(ctx, pluginKey);
    const record: Record<string, PrefsValue> = {};
    try {
      if (fileIo.accessSync(path)) {
        const raw: string = fileIo.readTextSync(path);
        const parsed: Record<string, Object> = JSON.parse(raw) as Record<string, Object>;
        const keys: string[] = Object.keys(parsed);
        for (const key of keys) {
          const v: Object | undefined = parsed[key];
          if (typeof v === 'string' || typeof v === 'number' || typeof v === 'boolean') {
            record[key] = v;
          }
        }
      }
    } catch (e) {
      const err = e as BusinessError;
      console.error(`prefs read failed (${pluginKey}): ${err.message}`);
    }
    PluginPrefsStore.cache.set(pluginKey, record);
    return record;
  }

  private static save(ctx: common.Context, pluginKey: string, record: Record<string, PrefsValue>): void {
    const path: string = PluginPrefsStore.pathOf(ctx, pluginKey);
    const raw: string = JSON.stringify(record);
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
      throw new Error(`偏好写入失败 (${pluginKey}): ${err.message}`);
    }
  }

  /** 读单个偏好；不存在返回 def */
  public static get(ctx: common.Context, pluginKey: string, key: string, def: PrefsValue): PrefsValue {
    const record: Record<string, PrefsValue> = PluginPrefsStore.load(ctx, pluginKey);
    const v: PrefsValue | undefined = record[key];
    return v === undefined ? def : v;
  }

  /** 写单个偏好（透盘） */
  public static set(ctx: common.Context, pluginKey: string, key: string, value: PrefsValue): void {
    const record: Record<string, PrefsValue> = PluginPrefsStore.load(ctx, pluginKey);
    record[key] = value;
    PluginPrefsStore.save(ctx, pluginKey, record);
  }

  /** 读整表（UI 编辑用；返回缓存副本，不回传内部引用） */
  public static getAll(ctx: common.Context, pluginKey: string): Record<string, PrefsValue> {
    const record: Record<string, PrefsValue> = PluginPrefsStore.load(ctx, pluginKey);
    const out: Record<string, PrefsValue> = {};
    const keys: string[] = Object.keys(record);
    for (const key of keys) {
      out[key] = record[key];
    }
    return out;
  }

  /** 合并写入（UI 保存用）：只更新传入键，保留插件内部键（token/缓存等） */
  public static setAll(ctx: common.Context, pluginKey: string, values: Record<string, PrefsValue>): void {
    const record: Record<string, PrefsValue> = PluginPrefsStore.load(ctx, pluginKey);
    const keys: string[] = Object.keys(values);
    for (const key of keys) {
      const v: PrefsValue | undefined = values[key];
      if (v !== undefined) {
        record[key] = v;
      }
    }
    PluginPrefsStore.save(ctx, pluginKey, record);
  }
}
