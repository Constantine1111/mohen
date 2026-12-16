/**
 * 墨痕 Mohen - 图源管理页（NavDestination，经 router_map 注册）
 * 对应 Mihon 的 SourcesScreen（源列表 + 启用开关）。
 */

import { picker } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { pageGlowColors } from '../components/Glass';
import { LocalEventBus, EVENT_SOURCE_CHANGED } from '../common/EventBus';
import { LocalImportResult, LocalImportService } from '../common/LocalImportService';
import { ArchiveImportService } from '../common/ArchiveImportService';
import { LegadoImportService, LegadoImportResult } from '../common/LegadoImportService';
import { getDisabledSourceIds, setSourceEnabled } from '../data/MangaRepository';
import { ImportedPluginStore } from '../plugin/ImportedPluginStore';
import { JSPluginSourceAdapter } from '../plugin/JSPluginSourceAdapter';
import { PluginManager } from '../plugin/PluginManager';
import { SourcePrefsSheet } from '../plugin/SourcePrefsSheet';
import { CatalogueSource } from '../source/CatalogueSource';
import { LocalSource } from '../source/LocalSource';
import { SourceManager } from '../source/SourceManager';
import { showToast } from '../common/Toast';

@Component
struct SourceManagePage {
  @State sources: CatalogueSource[] = [];
  @State disabledIds: Set<number> = new Set();
  @State importing: boolean = false;
  /** 本地漫画文件夹导入进行中（行内入口文案切换 + 防重入） */
  @State importingLocal: boolean = false;
  @State localImportLabel: string = '导入漫画';
  /** CBZ/ZIP 导入进行中（防重入 + 文案） */
  @State importingArchive: boolean = false;
  @State archiveImportLabel: string = '导入 ZIP';
  /** 源设置编辑弹层（v0.9.5 抽取为共享组件 SourcePrefsSheet，宿主只持目标 id） */
  @State prefsTargetId: number = -1;
  private pathStack: NavPathStack = new NavPathStack();
  /** 源列表刷新监听（仓库安装后返回本页时列表即时更新；网页版造源工坊产物经「导入插件」进入同链路） */
  private reloadListener: () => void = (): void => {
    this.load();
  };

  aboutToAppear(): void {
    this.load();
    LocalEventBus.on(EVENT_SOURCE_CHANGED, this.reloadListener);
  }

  aboutToDisappear(): void {
    LocalEventBus.off(EVENT_SOURCE_CHANGED, this.reloadListener);
  }

  private async load(): Promise<void> {
    try {
      this.disabledIds = await getDisabledSourceIds();
      this.sources = SourceManager.getSources();
    } catch (e) {
      this.sources = SourceManager.getSources();
    }
  }

  private async toggleSource(id: number, enabled: boolean): Promise<void> {
    const next: Set<number> = new Set(this.disabledIds);
    if (enabled) {
      next.delete(id);
    } else {
      next.add(id);
    }
    this.disabledIds = next;
    try {
      await setSourceEnabled(id, enabled);
      LocalEventBus.emit(EVENT_SOURCE_CHANGED);
    } catch (e) {
      showToast(this.getUIContext(), '保存失败');
      this.load();
    }
  }

  /** 打开源设置弹层：赋值目标 id，SourcePrefsSheet 经 @Watch 自动加载 */
  private openPrefs(id: number): void {
    this.prefsTargetId = id;
  }

  /** 选文件夹导入本地漫画（结构判定/拷贝见 LocalImportService） */
  private async pickAndImportLocal(): Promise<void> {
    if (this.importingLocal) {
      return;
    }
    const ctx = this.getUIContext().getHostContext();
    if (ctx === undefined) {
      showToast(this.getUIContext(), '导入失败');
      return;
    }
    // picker 阶段不置 importingLocal：picker 被系统中断时 select() 永不 settle，
    // 若此时禁用入口会卡死到重启；改为扫描/拷贝阶段（onProgress 首次回调）才防重入
    this.localImportLabel = '选择文件夹…';
    try {
      const results: LocalImportResult[] = await LocalImportService.importFromFolder(ctx.filesDir,
        (label: string) => {
          this.importingLocal = true;
          this.localImportLabel = label;
        });
      if (results.length === 1) {
        showToast(this.getUIContext(),
          `已导入「${results[0].title}」：${results[0].chapters} 章 ${results[0].pages} 页`);
      } else if (results.length > 1) {
        let chapters: number = 0;
        let pages: number = 0;
        for (const r of results) {
          chapters += r.chapters;
          pages += r.pages;
        }
        showToast(this.getUIContext(), `已导入 ${results.length} 部作品，共 ${chapters} 章 ${pages} 页`);
      }
      // 空数组 = 用户取消，不提示
    } catch (e) {
      const err = e as BusinessError;
      showToast(this.getUIContext(), err.message ?? '导入失败');
    } finally {
      this.importingLocal = false;
      this.localImportLabel = '导入漫画';
    }
  }

  /** 选 .cbz/.zip → 解压 → 走本地源导入（v0.13） */
  private async pickAndImportArchive(): Promise<void> {
    if (this.importingArchive) {
      return;
    }
    const ctx = this.getUIContext().getHostContext();
    if (ctx === undefined) {
      showToast(this.getUIContext(), '导入失败');
      return;
    }
    this.archiveImportLabel = '选择文件…';
    try {
      const results: LocalImportResult[] = await ArchiveImportService.importArchive(
        ctx.filesDir, (label: string): void => {
          this.importingArchive = true;
          this.archiveImportLabel = label.length > 12 ? label.substring(0, 12) : label;
        });
      if (results.length === 1) {
        showToast(this.getUIContext(),
          `已导入「${results[0].title}」：${results[0].chapters} 章 ${results[0].pages} 页`);
      } else if (results.length > 1) {
        showToast(this.getUIContext(), `已导入 ${results.length} 部作品`);
      }
    } catch (e) {
      const err = e as BusinessError;
      showToast(this.getUIContext(), err.message ?? '导入失败');
    } finally {
      this.importingArchive = false;
      this.archiveImportLabel = '导入 ZIP';
    }
  }

  /** 选 Legado 书源 JSON → 转换 CSS 子集 → 导入（v0.13） */
  private async pickAndImportLegado(): Promise<void> {
    if (this.importing) {
      return;
    }
    this.importing = true;
    try {
      const result: LegadoImportResult = await LegadoImportService.importFromPicker();
      if (result.imported > 0) {
        SourceManager.invalidate();
        LocalEventBus.emit(EVENT_SOURCE_CHANGED);
        this.load();
      }
      let msg: string = `Legado: 导入 ${result.imported} 个`;
      if (result.failed > 0) {
        msg += `，跳过 ${result.failed} 个`;
      }
      if (result.skippedRules.length > 0) {
        msg += `（不兼容规则 ${result.skippedRules.length} 条）`;
      }
      showToast(this.getUIContext(), msg);
    } catch (e) {
      const err = e as BusinessError;
      showToast(this.getUIContext(), `导入失败: ${err.message ?? '格式错误'}`);
    } finally {
      this.importing = false;
    }
  }

  /** 选 .js 文件 → 校验导入 → 刷新列表 */
  private async pickAndImport(): Promise<void> {
    if (this.importing) {
      return;
    }
    const docPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker();
    const opts: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
    opts.maxSelectNumber = 1;
    opts.fileSuffixFilters = ['.js'];
    try {
      const uris: string[] = await docPicker.select(opts);
      if (uris.length === 0) {
        return;
      }
      this.importing = true;
      const code: string = ImportedPluginStore.readTextFromUri(uris[0]);
      const fileName: string = uris[0].substring(uris[0].lastIndexOf('/') + 1);
      await PluginManager.importPlugin(fileName, code);
      SourceManager.invalidate();
      LocalEventBus.emit(EVENT_SOURCE_CHANGED);
      showToast(this.getUIContext(), '导入成功');
      this.load();
    } catch (e) {
      const err = e as BusinessError;
      showToast(this.getUIContext(), `导入失败: ${err.message ?? '未知错误'}`);
    } finally {
      this.importing = false;
    }
  }

  /** 删除导入插件（确认后） */
  private confirmRemove(id: number, name: string): void {
    this.getUIContext().showAlertDialog({
      title: '删除插件',
      message: `确定删除「${name}」吗？相关收藏与进度记录保留。`,
      primaryButton: {
        value: '取消',
        action: (): void => {
        }
      },
      secondaryButton: {
        value: '删除',
        fontColor: $r('app.color.danger'),
        action: (): void => {
          const ok: boolean = PluginManager.removePlugin(id);
          if (ok) {
            SourceManager.invalidate();
            LocalEventBus.emit(EVENT_SOURCE_CHANGED);
            showToast(this.getUIContext(), '已删除');
          } else {
            showToast(this.getUIContext(), '删除失败');
          }
          this.load();
        }
      }
    });
  }

  build() {
    NavDestination() {
      Stack() {
        Column() {
          List({ space: 0 }) {
          ForEach(this.sources, (s: CatalogueSource) => {
            ListItem() {
              Row({ space: 12 }) {
                Column({ space: 3 }) {
                  Text(s.getName())
                    .fontSize(15)
                    .fontWeight(FontWeight.Medium)
                    .fontColor($r('app.color.text_primary'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text(`ID ${s.getId()}`)
                    .fontSize(12)
                    .fontColor($r('app.color.text_secondary'))
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)

                if (s instanceof JSPluginSourceAdapter) {
                  Text('设置')
                    .fontSize(13)
                    .fontColor($r('app.color.accent'))
                    .padding({ left: 10, right: 10, top: 6, bottom: 6 })
                    .onClick(() => {
                      this.openPrefs(s.getId());
                    })
                  Text('调试')
                    .fontSize(13)
                    .fontColor($r('app.color.accent'))
                    .padding({ left: 10, right: 10, top: 6, bottom: 6 })
                    .onClick(() => {
                      this.pathStack.pushPathByName('debugConsole', s.getId());
                    })
                  if (PluginManager.isImported(s.getId())) {
                    Text('删除')
                      .fontSize(13)
                      .fontColor($r('app.color.danger'))
                      .padding({ left: 10, right: 10, top: 6, bottom: 6 })
                      .onClick(() => {
                        this.confirmRemove(s.getId(), s.getName());
                      })
                  }
                }

                if (s instanceof LocalSource) {
                  Text(this.localImportLabel)
                    .fontSize(13)
                    .fontColor($r('app.color.accent'))
                    .padding({ left: 10, right: 10, top: 6, bottom: 6 })
                    .enabled(!this.importingLocal)
                    .onClick(() => {
                      this.pickAndImportLocal();
                    })
                  Text(this.archiveImportLabel)
                    .fontSize(13)
                    .fontColor($r('app.color.accent'))
                    .padding({ left: 6, right: 6, top: 6, bottom: 6 })
                    .enabled(!this.importingArchive)
                    .onClick(() => {
                      this.pickAndImportArchive();
                    })
                }

                Toggle({ type: ToggleType.Switch, isOn: !this.disabledIds.has(s.getId()) })
                  .selectedColor($r('app.color.accent'))
                  .onChange((isOn: boolean) => {
                    if (isOn === !this.disabledIds.has(s.getId())) {
                      return;
                    }
                    this.toggleSource(s.getId(), isOn);
                  })
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 12, bottom: 12 })
              .margin({ bottom: 8 })
              .backgroundColor($r('app.color.surface_translucent'))
              .borderRadius(16)
              .border({ width: 0.5, color: $r('app.color.surface_border') })
              .shadow({
                radius: 10,
                color: $r('app.color.shadow_soft'),
                offsetX: 0,
                offsetY: 4
              })
            }
          }, (s: CatalogueSource) => `src-${s.getId()}`)
        }
        .width('100%')
        .constraintSize({ maxWidth: 720 })
        .layoutWeight(1)
        .padding({ bottom: 4 })
        .scrollBar(BarState.Off)

        // 底部入口：插件仓库 / WebDAV（覆盖 NAS）/ 导入插件 / 导入 Legado
        Column({ space: 8 }) {
          Row({ space: 8 }) {
            Button('插件仓库')
              .fontSize(13)
              .height(40)
              .layoutWeight(1)
              .backgroundColor($r('app.color.surface_translucent'))
              .fontColor($r('app.color.accent'))
              .border({ width: 0.5, color: $r('app.color.surface_border') })
              .onClick(() => {
                this.pathStack.pushPathByName('pluginRepo', '');
              })
            Button('WebDAV 服务器')
              .fontSize(13)
              .height(40)
              .layoutWeight(1)
              .backgroundColor($r('app.color.surface_translucent'))
              .fontColor($r('app.color.accent'))
              .border({ width: 0.5, color: $r('app.color.surface_border') })
              .onClick(() => {
                this.pathStack.pushPathByName('webdavManage', '');
              })
          }
          .width('100%')
          Row({ space: 8 }) {
            Button(this.importing ? '导入中…' : '导入插件 (.js)')
              .fontSize(13)
              .height(40)
              .layoutWeight(1)
              .backgroundColor($r('app.color.accent'))
              .enabled(!this.importing)
              .onClick(() => {
                this.pickAndImport();
              })
            Button('导入 Legado 源')
              .fontSize(13)
              .height(40)
              .layoutWeight(1)
              .backgroundColor($r('app.color.chip_bg'))
              .fontColor($r('app.color.text_primary'))
              .enabled(!this.importing)
              .onClick(() => {
                this.pickAndImportLegado();
              })
          }
          .width('100%')
        }
        .width('100%')
        .constraintSize({ maxWidth: 720 })
        .padding({ left: 16, right: 16, top: 10, bottom: 14 })
        }
        .width('100%')
        .height('100%')

        // 源设置编辑弹层（v0.9.5 起为共享组件 SourcePrefsSheet）
        SourcePrefsSheet({ targetId: this.prefsTargetId })
      }
      .width('100%')
      .height('100%')
    }
    .title('图源管理')
    .backgroundColor($r('app.color.page_bg'))
    .linearGradient({ angle: 180, colors: pageGlowColors() })
    .onReady((ctx: NavDestinationContext) => {
      this.pathStack = ctx.pathStack;
    })
  }
}

@Builder
export function SourceManageBuilder(name: string) {
  if (name === 'sourceManage') {
    SourceManagePage()
  }
}
