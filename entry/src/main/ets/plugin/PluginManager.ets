/**
 * 墨痕 Mohen - 插件管理器（v0.4 起，v0.6 全源插件化）
 * v0.6：内置插件清单清空，所有源以独立 .js 文件交付，
 * 由用户经「导入插件 (.js)」装入（沙箱试装→校验→落盘→挂载）。
 * 适配器 fetch 前等待 readyPromise，装载失败快速失败。
 */

import { util } from '@kit.ArkTS';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { ImportedPluginRecord, ImportedPluginStore } from './ImportedPluginStore';
import { JSPluginSourceAdapter } from './JSPluginSourceAdapter';
import { JSRuntimeHub } from './JSRuntimeHub';
import { PluginPrefsStore, PrefsValue } from './PluginPrefsStore';
import { PluginRepoStore } from './PluginRepoStore';
import { RepoPluginEntry } from './PluginRepoService';
import { LocalEventBus, EVENT_SOURCE_CHANGED } from '../common/EventBus';

const PM_TAG: string = 'MohenPlugin';
/**
 * 导入插件 id 起点（避开内置插件 1001xx 与原生源 1000xx）。
 * 【注意】不可逆约定（ADR-11）：安装 id 一经分配并写入 registry.json 即永不改变——
 * DB 的 manga.sourceId 外键靠它关联收藏/进度/历史，换 id = 用户书架数据脱链。
 * 仓库侧同理：index.json 的插件 id/file 与插件 meta() 内的 200xxx 也永不更改，
 * 仓库更新只换脚本内容、只递增 version，绝不动 id。
 */
const IMPORTED_ID_BASE: number = 100201;
/** 导入插件装载沙箱临时 key */
const IMPORT_TMP_KEY: string = '__import_tmp';
/** 导入插件默认图片请求头（meta 校验后若无 reqHeaders 用这个） */
const DEFAULT_IMAGE_HEADERS: Record<string, string> = {
  'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36'
};

/** select 型设置字段候选（label 显示 / value 存 prefs） */
export interface PrefOption {
  label: string;
  value: string;
}

/** 源设置字段（插件 prefsSchema() 声明，「源管理 → 设置」渲染编辑） */
export interface PrefField {
  key: string;
  title: string;
  /** string | password | select */
  type: string;
  /** type=select 时的候选 */
  options: PrefOption[];
  /** 字段说明（弹层小字，可空） */
  hint: string;
  /** 默认值（select 初始选中 / string 占位提示，可空） */
  def: string;
}

/** 内置插件清单条目（对应 Mihon 扩展的 name/lang/pkg 元数据） */
export interface PluginManifestEntry {
  id: number;
  name: string;
  lang: string;
  /** rawfile 内相对路径，如 plugin/jiuling.js；导入插件为 filesDir/plugin/ 下文件名 */
  file: string;
  version: number;
  /** 封面/正文图片请求头（防盗链），UI 同步可用 */
  imageHeaders: Record<string, string>;
  /** true=rawfile 内置；false=用户导入（filesDir） */
  bundled: boolean;
}

/** 沙箱试装校验结果（meta 名称 + meta.id 身份 + 采集的图片请求头） */
interface SandboxCheck {
  name: string;
  /** 插件自述 meta.id（声明式身份，缺失为 ''）：跨仓改名时的认领凭证 */
  metaId: string;
  imageHeaders: Record<string, string>;
}

export class PluginManager {
  /**
   * v0.6 全源插件化：内置插件清单清空（九零/漫画1234/瓜子改为随包交付的
   * 独立 .js 文件，由用户经「导入插件 (.js)」装回），entries 仅保留结构。
   */
  private static entries: PluginManifestEntry[] = [];
  private static adapters: JSPluginSourceAdapter[] = [];
  private static appContext: common.Context | null = null;
  private static initialized: boolean = false;
  /** 启动装载中插件计数：全部装载（含失败）完成后广播一次源就绪 */
  private static pendingMounts: number = 0;

  /** Index aboutToAppear 调用：同步创建适配器，异步装载插件代码 */
  public static init(ctx: common.Context): void {
    if (PluginManager.initialized) {
      return;
    }
    PluginManager.initialized = true;
    PluginManager.appContext = ctx;
    JSRuntimeHub.setAppContext(ctx);
    for (const entry of PluginManager.entries) {
      const adapter: JSPluginSourceAdapter = new JSPluginSourceAdapter(entry);
      PluginManager.adapters.push(adapter);
      PluginManager.trackMount(adapter, entry);
    }
    PluginManager.mountImported(ctx);
  }

  /**
   * 启动挂载统一入口：失败标记快速失败，全部结束后广播 EVENT_SOURCE_CHANGED，
   * 书架页借此重试冷启早期失败的封面解析（插件就绪前网络/JS 瞬断的自愈通道）。
   */
  private static trackMount(adapter: JSPluginSourceAdapter, entry: PluginManifestEntry): void {
    PluginManager.pendingMounts++;
    PluginManager.mount(adapter, entry)
      .catch((e: BusinessError) => {
        hilog.error(0x0000, PM_TAG, `插件 ${entry.name} 装载失败: ${e.message}`);
        adapter.markFailed(new Error(e.message));
      })
      .finally(() => {
        PluginManager.pendingMounts--;
        if (PluginManager.pendingMounts === 0) {
          hilog.info(0x0000, PM_TAG, '全部插件装载流程结束，广播源就绪');
          LocalEventBus.emit(EVENT_SOURCE_CHANGED);
        }
      });
  }

  public static getSources(): JSPluginSourceAdapter[] {
    return PluginManager.adapters;
  }

  /** 是否为用户导入的插件源（可删除） */
  public static isImported(id: number): boolean {
    return id >= IMPORTED_ID_BASE;
  }

  private static findAdapter(id: number): JSPluginSourceAdapter | undefined {
    return PluginManager.adapters.find(
      (a: JSPluginSourceAdapter): boolean => a.getId() === id);
  }

  /**
   * 取源设置字段表（v0.8）：invoke('prefsSchema') 解析校验。
   * 插件未声明 prefsSchema 或解析失败 → 空表（该源无需配置）。
   */
  public static async getPrefsSchema(id: number): Promise<PrefField[]> {
    const adapter: JSPluginSourceAdapter | undefined = PluginManager.findAdapter(id);
    if (adapter === undefined) {
      return [];
    }
    try {
      const raw: string = await JSRuntimeHub.invoke(adapter.getPluginKey(), 'prefsSchema', []);
      const arr: object[] = JSON.parse(raw) as object[];
      if (!Array.isArray(arr)) {
        return [];
      }
      const out: PrefField[] = [];
      for (const item of arr) {
        const rec: Record<string, Object> = item as Record<string, Object>;
        const key: Object | undefined = rec['key'];
        const title: Object | undefined = rec['title'];
        const type: Object | undefined = rec['type'];
        if (typeof key === 'string' && key !== '' && typeof title === 'string') {
          const fieldType: string = typeof type === 'string' && type !== '' ? type : 'string';
          const hint: Object | undefined = rec['hint'];
          const def: Object | undefined = rec['def'];
          const options: PrefOption[] = [];
          if (fieldType === 'select') {
            const optArr: object[] = rec['options'] as object[];
            if (Array.isArray(optArr)) {
              for (const opt of optArr) {
                const optRec: Record<string, Object> = opt as Record<string, Object>;
                const label: Object | undefined = optRec['label'];
                const value: Object | undefined = optRec['value'];
                if (typeof label === 'string' && typeof value === 'string') {
                  options.push({ label: label, value: value });
                }
              }
            }
          }
          out.push({
            key: key,
            title: title,
            type: fieldType,
            options: options,
            hint: typeof hint === 'string' ? hint : '',
            def: typeof def === 'string' ? def : ''
          });
        }
      }
      return out;
    } catch (e) {
      return [];
    }
  }

  /** 读源设置当前值（编辑对话框初值） */
  public static getPrefsValues(id: number): Record<string, PrefsValue> {
    const ctx: common.Context | null = PluginManager.appContext;
    const adapter: JSPluginSourceAdapter | undefined = PluginManager.findAdapter(id);
    if (ctx === null || adapter === undefined) {
      return {};
    }
    return PluginPrefsStore.getAll(ctx, adapter.getPluginKey());
  }

  /** 保存源设置（整表覆写；沙箱 mochen.prefs 下次读取即见） */
  public static savePrefsValues(id: number, values: Record<string, PrefsValue>): void {
    const ctx: common.Context | null = PluginManager.appContext;
    const adapter: JSPluginSourceAdapter | undefined = PluginManager.findAdapter(id);
    if (ctx === null || adapter === undefined) {
      return;
    }
    PluginPrefsStore.setAll(ctx, adapter.getPluginKey(), values);
  }

  /** 当前导入记录（UI 读取安装状态用） */
  public static getRecords(): ImportedPluginRecord[] {
    const ctx: common.Context | null = PluginManager.appContext;
    if (ctx === null) {
      return [];
    }
    return ImportedPluginStore.loadRecords(ctx);
  }

  /** 已添加的仓库地址列表 */
  public static getRepos(): string[] {
    const ctx: common.Context | null = PluginManager.appContext;
    if (ctx === null) {
      return [];
    }
    return PluginRepoStore.loadRepos(ctx);
  }

  /** 添加仓库地址（PluginRepoStore 校验/去重） */
  public static addRepo(url: string): boolean {
    const ctx: common.Context | null = PluginManager.appContext;
    if (ctx === null) {
      throw new Error('应用未初始化');
    }
    return PluginRepoStore.addRepo(ctx, url);
  }

  /** 删除仓库地址 */
  public static removeRepo(url: string): boolean {
    const ctx: common.Context | null = PluginManager.appContext;
    if (ctx === null) {
      return false;
    }
    return PluginRepoStore.removeRepo(ctx, url);
  }

  /**
   * 下一个导入插件 id（顺序分配，100201 起）。
   * v0.9.8：分配基于持久化「已分配 id 高水位」（plugin/id_high_water.json）——
   * 删除插件只摘适配器不回退水位，杜绝「删掉最大 id 插件后新导入（meta.id/name
   * 均不同）拿到复用 id」把旧插件遗留的收藏/进度串到新插件上（ADR-11 根因）。
   * registry/适配器现存 id 仍参与取 max：水位文件丢失或旧版本升级时不回退。
   * 【注意】本方法只服务「全新安装」；已装插件的更新必须复用 registry 里的原 id
   * （见 installFromRepo 原位更新路径），绝不允许经此换号——换号即断链。
   */
  private static nextImportedId(ctx: common.Context): number {
    let nextId: number = IMPORTED_ID_BASE;
    const highWater: number = ImportedPluginStore.loadIdHighWater(ctx);
    if (highWater + 1 > nextId) {
      nextId = highWater + 1;
    }
    for (const adapter of PluginManager.adapters) {
      if (adapter.getId() >= nextId) {
        nextId = adapter.getId() + 1;
      }
    }
    for (const record of ImportedPluginStore.loadRecords(ctx)) {
      if (record.id >= nextId) {
        nextId = record.id + 1;
      }
    }
    ImportedPluginStore.saveIdHighWater(ctx, nextId);
    return nextId;
  }

  /** 沙箱试装校验结果（meta 名称 + meta.id 身份 + 图片请求头） */
  private static async validateInSandbox(code: string): Promise<SandboxCheck> {
    await JSRuntimeHub.loadPlugin(IMPORT_TMP_KEY, code);
    const metaRaw: string = await JSRuntimeHub.invoke(IMPORT_TMP_KEY, 'meta', []);
    const meta: Record<string, Object> = JSON.parse(metaRaw) as Record<string, Object>;
    const name: Object | undefined = meta['name'];
    if (typeof name !== 'string' || name.trim() === '') {
      throw new Error('meta() 未返回有效 name，不是墨痕插件');
    }
    const pluginName: string = name.trim();
    const metaIdRaw: Object | undefined = meta['id'];
    const metaId: string = typeof metaIdRaw === 'string' ? metaIdRaw.trim() : '';
    let imageHeaders: Record<string, string> = DEFAULT_IMAGE_HEADERS;
    try {
      const hdrRaw: string = await JSRuntimeHub.invoke(IMPORT_TMP_KEY, 'reqHeaders', []);
      const hdr: Record<string, Object> = JSON.parse(hdrRaw) as Record<string, Object>;
      const parsed: Record<string, string> = {};
      const keys: string[] = Object.keys(hdr);
      for (const key of keys) {
        const v: Object | undefined = hdr[key];
        if (typeof v === 'string' && v !== '') {
          parsed[key] = v;
        }
      }
      if (Object.keys(parsed).length > 0) {
        imageHeaders = parsed;
      }
    } catch (e) {
      imageHeaders = DEFAULT_IMAGE_HEADERS;
    }
    const check: SandboxCheck = { name: pluginName, metaId: metaId, imageHeaders: imageHeaders };
    return check;
  }

  /** 新建适配器并异步挂载（导入与仓库安装共用） */
  private static mountNewAdapter(id: number, name: string, file: string,
    imageHeaders: Record<string, string>): JSPluginSourceAdapter {
    const entry: PluginManifestEntry = {
      id: id,
      name: name,
      lang: 'zh',
      file: file,
      version: 1,
      bundled: false,
      imageHeaders: imageHeaders
    };
    const adapter: JSPluginSourceAdapter = new JSPluginSourceAdapter(entry);
    PluginManager.adapters.push(adapter);
    PluginManager.mount(adapter, entry)
      .catch((e: BusinessError) => {
        hilog.error(0x0000, PM_TAG, `插件 ${name} 挂载失败: ${e.message}`);
        adapter.markFailed(new Error(e.message));
      });
    return adapter;
  }

  /**
   * 本地导入插件：读取 JS 文本 → 沙箱试装（临时 key）→ meta() 校验取名称
   * → 分配导入 id → 落盘（registry + 脚本）→ 正式挂载。
   * 校验失败抛 Error（不留垃圾文件）。
   */
  public static async importPlugin(fileName: string, code: string): Promise<JSPluginSourceAdapter> {
    const ctx: common.Context | null = PluginManager.appContext;
    if (ctx === null) {
      throw new Error('应用未初始化');
    }
    if (code.trim() === '') {
      throw new Error('文件内容为空');
    }
    const check: SandboxCheck = await PluginManager.validateInSandbox(code);
    const nextId: number = PluginManager.nextImportedId(ctx);
    const storedFile: string = ImportedPluginStore.writeCode(ctx, nextId, fileName, code);
    const records: ImportedPluginRecord[] = ImportedPluginStore.loadRecords(ctx);
    records.push(new ImportedPluginRecord(storedFile, nextId, check.name, '', '', 0, check.metaId));
    ImportedPluginStore.saveRecords(ctx, records);
    const adapter: JSPluginSourceAdapter =
      PluginManager.mountNewAdapter(nextId, check.name, storedFile, check.imageHeaders);
    hilog.info(0x0000, PM_TAG, `插件导入成功: ${check.name} (id=${nextId}, file=${storedFile})`);
    return adapter;
  }

  /**
   * 从仓库安装/更新插件（v0.7，v0.9.7 认领链引入 meta.id 身份）：
   * 1. 精确匹配已装：同仓库 + 同插件 id → 原位更新（id 不变，收藏/进度不脱链；
   *    覆盖脚本文件 + 重挂沙箱 + 刷新适配器名称/图片头 + 记录新版本）
   * 2. meta.id 认领：插件自述身份一致（meta.id 非空且相等）→ 视为同一插件，
   *    跨仓搬家/改名也认回原 id 原位更新（身份凭证优先于名称）
   * 3. name 认领（legacy 兜底）：本地导入（无仓库绑定）且 meta 名称相同 → 绑到仓库
   * 4. 都无 → 全新安装（同 importPlugin 流程 + 仓库元数据）
   * 返回 'updated' | 'installed'。
   */
  public static async installFromRepo(repoUrl: string, plugin: RepoPluginEntry,
    code: string): Promise<string> {
    const ctx: common.Context | null = PluginManager.appContext;
    if (ctx === null) {
      throw new Error('应用未初始化');
    }
    if (code.trim() === '') {
      throw new Error('插件文件内容为空');
    }
    const check: SandboxCheck = await PluginManager.validateInSandbox(code);
    const records: ImportedPluginRecord[] = ImportedPluginStore.loadRecords(ctx);
    let hit: ImportedPluginRecord | undefined =
      records.find((r: ImportedPluginRecord): boolean =>
        r.repoUrl === repoUrl && r.repoId === plugin.id);
    if (hit === undefined && check.metaId !== '') {
      hit = records.find((r: ImportedPluginRecord): boolean => r.metaId === check.metaId);
    }
    if (hit === undefined) {
      hit = records.find((r: ImportedPluginRecord): boolean =>
        r.repoUrl === '' && r.repoId === '' && r.name === check.name);
    }
    if (hit !== undefined) {
      const target: ImportedPluginRecord = hit;
      const newFile: string = ImportedPluginStore.writeCode(ctx, target.id, plugin.file, code);
      if (newFile !== target.file) {
        ImportedPluginStore.deleteCode(ctx, target.file);
      }
      target.file = newFile;
      target.name = check.name;
      target.repoUrl = repoUrl;
      target.repoId = plugin.id;
      target.version = plugin.version;
      if (check.metaId !== '') {
        target.metaId = check.metaId;
      }
      ImportedPluginStore.saveRecords(ctx, records);
      const adapter: JSPluginSourceAdapter | undefined =
        PluginManager.adapters.find((a: JSPluginSourceAdapter): boolean =>
          a.getId() === target.id);
      if (adapter !== undefined) {
        adapter.updateMeta(check.name, check.imageHeaders);
        JSRuntimeHub.loadPlugin(adapter.getPluginKey(), code)
          .then(() => {
            adapter.markReady();
            hilog.info(0x0000, PM_TAG, `仓库插件已重挂: ${check.name} (id=${target.id})`);
          })
          .catch((e: BusinessError) => {
            hilog.error(0x0000, PM_TAG, `仓库插件重挂失败: ${check.name}: ${e.message}`);
            adapter.markFailed(new Error(e.message));
          });
      }
      hilog.info(0x0000, PM_TAG,
        `仓库插件更新成功: ${check.name} v${plugin.version} (id=${target.id})`);
      return 'updated';
    }
    const nextId: number = PluginManager.nextImportedId(ctx);
    const storedFile: string = ImportedPluginStore.writeCode(ctx, nextId, plugin.file, code);
    records.push(new ImportedPluginRecord(storedFile, nextId, check.name,
      repoUrl, plugin.id, plugin.version, check.metaId));
    ImportedPluginStore.saveRecords(ctx, records);
    PluginManager.mountNewAdapter(nextId, check.name, storedFile, check.imageHeaders);
    hilog.info(0x0000, PM_TAG,
      `仓库插件安装成功: ${check.name} v${plugin.version} (id=${nextId}, repo=${repoUrl})`);
    return 'installed';
  }

  /** 删除导入插件（registry 去项 + 删文件 + 摘除适配器；沙箱残留无害。
   *  id 高水位不回退（见 nextImportedId）：防止新导入复用已删 id 串掉遗留数据） */
  public static removePlugin(id: number): boolean {
    const ctx: common.Context | null = PluginManager.appContext;
    if (ctx === null || !PluginManager.isImported(id)) {
      return false;
    }
    const records: ImportedPluginRecord[] = ImportedPluginStore.loadRecords(ctx);
    const hit: ImportedPluginRecord | undefined =
      records.find((r: ImportedPluginRecord): boolean => r.id === id);
    const rest: ImportedPluginRecord[] =
      records.filter((r: ImportedPluginRecord): boolean => r.id !== id);
    if (hit === undefined) {
      return false;
    }
    ImportedPluginStore.deleteCode(ctx, hit.file);
    ImportedPluginStore.saveRecords(ctx, rest);
    PluginManager.adapters =
      PluginManager.adapters.filter((a: JSPluginSourceAdapter): boolean => a.getId() !== id);
    hilog.info(0x0000, PM_TAG, `插件已删除: ${hit.name} (id=${id})`);
    return true;
  }

  /** 启动时装载导入插件（registry 逐条；单条失败不影响其余） */
  private static mountImported(ctx: common.Context): void {
    const records: ImportedPluginRecord[] = ImportedPluginStore.loadRecords(ctx);
    // 水位回填：旧版本分配的 id（尚无水位文件）在插件仍装着时并入水位——
    // 升级到本版本后启动一次即受复用保护（回填只增不减）
    let backfill: number = ImportedPluginStore.loadIdHighWater(ctx);
    for (const record of records) {
      if (record.id > backfill) {
        backfill = record.id;
      }
    }
    if (backfill > 0) {
      ImportedPluginStore.saveIdHighWater(ctx, backfill);
    }
    for (const record of records) {
      let code: string;
      try {
        code = ImportedPluginStore.readCode(ctx, record.file);
      } catch (e) {
        hilog.error(0x0000, PM_TAG, `导入插件读取失败: ${record.file}`);
        continue;
      }
      const entry: PluginManifestEntry = {
        id: record.id,
        name: record.name,
        lang: 'zh',
        file: record.file,
        version: 1,
        bundled: false,
        imageHeaders: DEFAULT_IMAGE_HEADERS
      };
      const adapter: JSPluginSourceAdapter = new JSPluginSourceAdapter(entry);
      PluginManager.adapters.push(adapter);
      PluginManager.trackMount(adapter, entry);
    }
  }

  /** 读取插件源码并注入沙箱，invoke('meta') 校验装载结果 */
  private static async mount(adapter: JSPluginSourceAdapter, entry: PluginManifestEntry): Promise<void> {
    const ctx: common.Context | null = PluginManager.appContext;
    if (ctx === null) {
      throw new Error('app context missing');
    }
    let code: string;
    if (entry.bundled) {
      let raw: Uint8Array;
      try {
        raw = await ctx.resourceManager.getRawFileContent(entry.file);
      } catch (e) {
        const err = e as BusinessError;
        throw new Error(`read bundled plugin ${entry.file} failed: ${err.message}`);
      }
      code = util.TextDecoder.create('utf-8').decodeToString(raw);
    } else {
      code = ImportedPluginStore.readCode(ctx, entry.file);
    }
    await JSRuntimeHub.loadPlugin(adapter.getPluginKey(), code);
    const metaRaw: string = await JSRuntimeHub.invoke(adapter.getPluginKey(), 'meta', []);
    adapter.markReady();
    hilog.info(0x0000, PM_TAG,
      `插件就绪: ${entry.name} (id=${entry.id}) meta=${metaRaw.substring(0, 120)}`);
  }
}
