/**
 * 墨痕 Mohen - 图源管理页（NavDestination，经 router_map 注册）
 * 对应 Mihon 的 SourcesScreen（源列表 + 启用开关）。
 */

import { picker } from '@kit.CoreFileKit';
import { display } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { LocalEventBus, EVENT_SOURCE_CHANGED } from '../common/EventBus';
import { getDisabledSourceIds, setSourceEnabled } from '../data/MangaRepository';
import { ImportedPluginStore } from '../plugin/ImportedPluginStore';
import { JSPluginSourceAdapter } from '../plugin/JSPluginSourceAdapter';
import { PrefField, PrefOption, PluginManager } from '../plugin/PluginManager';
import { PrefsValue } from '../plugin/PluginPrefsStore';
import { CatalogueSource } from '../source/CatalogueSource';
import { SourceManager } from '../source/SourceManager';

@Component
struct SourceManagePage {
  @State sources: CatalogueSource[] = [];
  @State disabledIds: Set<number> = new Set();
  @State importing: boolean = false;
  /** 源设置编辑弹层（v0.8） */
  @State prefsOpen: boolean = false;
  @State prefsFields: PrefField[] = [];
  @State prefsValues: string[] = [];
  @State prefsTargetId: number = -1;
  @State prefsTargetName: string = '';
  @State prefsLoading: boolean = false;
  /** 字段滚动区高度上限（vp，按屏幕高度自适应，v0.8.2 小屏修复） */
  private prefsScrollMaxVp: number = 320;
  private pathStack: NavPathStack = new NavPathStack();

  aboutToAppear(): void {
    this.load();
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
      this.getUIContext().getPromptAction().showToast({ message: '保存失败' });
      this.load();
    }
  }

  /** 打开源设置弹层（v0.8）：取 prefsSchema，无字段提示无可配置项 */
  private async openPrefs(id: number, name: string): Promise<void> {
    if (this.prefsLoading) {
      return;
    }
    this.prefsLoading = true;
    try {
      const fields: PrefField[] = await PluginManager.getPrefsSchema(id);
      if (fields.length === 0) {
        this.getUIContext().getPromptAction().showToast({ message: '「' + name + '」暂无可配置项' });
        return;
      }
      const current: Record<string, PrefsValue> = PluginManager.getPrefsValues(id);
      const values: string[] = [];
      for (const field of fields) {
        const v: PrefsValue | undefined = current[field.key];
        let s: string = v === undefined ? '' : String(v);
        if (s === '' && field.type === 'select' && field.def !== '') {
          s = field.def;
        }
        values.push(s);
      }
      this.prefsFields = fields;
      this.prefsValues = values;
      this.prefsTargetId = id;
      this.prefsTargetName = name;
      const disp: display.Display = display.getDefaultDisplaySync();
      this.prefsScrollMaxVp = Math.floor(px2vp(disp.height) * 0.55);
      this.prefsOpen = true;
    } finally {
      this.prefsLoading = false;
    }
  }

  /** 保存源设置（整表覆写） */
  private savePrefs(): void {
    if (this.prefsTargetId < 0) {
      this.prefsOpen = false;
      return;
    }
    const values: Record<string, PrefsValue> = {};
    for (let i = 0; i < this.prefsFields.length; i++) {
      values[this.prefsFields[i].key] = this.prefsValues[i];
    }
    PluginManager.savePrefsValues(this.prefsTargetId, values);
    this.getUIContext().getPromptAction().showToast({ message: '已保存' });
    this.prefsOpen = false;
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
      this.getUIContext().getPromptAction().showToast({ message: '导入成功' });
      this.load();
    } catch (e) {
      const err = e as BusinessError;
      this.getUIContext().getPromptAction()
        .showToast({ message: `导入失败: ${err.message ?? '未知错误'}` });
    } finally {
      this.importing = false;
    }
  }

  /** 删除导入插件（确认后） */
  private confirmRemove(id: number, name: string): void {
    AlertDialog.show({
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
            this.getUIContext().getPromptAction().showToast({ message: '已删除' });
          } else {
            this.getUIContext().getPromptAction().showToast({ message: '删除失败' });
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
                      this.openPrefs(s.getId(), s.getName());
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
              .backgroundColor($r('app.color.card_bg'))
            }
          }, (s: CatalogueSource) => `src-${s.getId()}`)
        }
        .width('100%')
        .constraintSize({ maxWidth: 720 })
        .layoutWeight(1)
        .divider({
          strokeWidth: 1,
          color: $r('app.color.divider'),
          startMargin: 16,
          endMargin: 16
        })

        // 底部导入入口
        Row({ space: 10 }) {
          Button('插件仓库')
            .fontSize(14)
            .height(42)
            .layoutWeight(1)
            .backgroundColor($r('app.color.card_bg'))
            .fontColor($r('app.color.accent'))
            .onClick(() => {
              this.pathStack.pushPathByName('pluginRepo', '');
            })
          Button(this.importing ? '导入中…' : '导入插件 (.js)')
            .fontSize(14)
            .height(42)
            .layoutWeight(1)
            .backgroundColor($r('app.color.accent'))
            .enabled(!this.importing)
            .onClick(() => {
              this.pickAndImport();
            })
        }
        .width('100%')
        .constraintSize({ maxWidth: 720 })
        .padding({ left: 16, right: 16, top: 10, bottom: 14 })
        }
        .width('100%')
        .height('100%')

        // 源设置编辑弹层（v0.8；v0.8.2 小屏自适应：字段区可滚动，按钮常驻卡片底部）
        if (this.prefsOpen) {
          Column() {
            Column({ space: 14 }) {
              Text(`「${this.prefsTargetName}」设置`)
                .fontSize(16)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.text_primary'))
              Scroll() {
                Column({ space: 14 }) {
                  ForEach(this.prefsFields, (f: PrefField, i: number) => {
                    Column({ space: 6 }) {
                      Text(f.title)
                        .fontSize(13)
                        .fontColor($r('app.color.text_secondary'))
                        .width('100%')
                      if (f.hint !== '') {
                        Text(f.hint)
                          .fontSize(11)
                          .fontColor($r('app.color.text_secondary'))
                          .width('100%')
                      }
                      if (f.type === 'select' && f.options.length > 0) {
                        Flex({ wrap: FlexWrap.Wrap }) {
                          ForEach(f.options, (opt: PrefOption) => {
                            Text(opt.label)
                              .fontSize(13)
                              .padding({ left: 14, right: 14, top: 7, bottom: 7 })
                              .borderRadius(14)
                              .backgroundColor(this.prefsValues[i] === opt.value
                                ? $r('app.color.accent') : $r('app.color.page_bg'))
                              .fontColor(this.prefsValues[i] === opt.value
                                ? Color.White : $r('app.color.text_secondary'))
                              .margin({ right: 8, bottom: 8 })
                              .onClick(() => {
                                this.prefsValues[i] = opt.value;
                              })
                          }, (opt: PrefOption) => `${f.key}-${opt.value}`)
                        }
                        .width('100%')
                      } else {
                        TextInput({ text: this.prefsValues[i], placeholder: f.def !== '' ? f.def : f.title })
                          .fontSize(14)
                          .height(44)
                          .width('100%')
                          .backgroundColor($r('app.color.page_bg'))
                          .type(f.type === 'password' ? InputType.Password : InputType.Normal)
                          .onChange((v: string) => {
                            this.prefsValues[i] = v;
                          })
                      }
                    }
                    .width('100%')
                  }, (f: PrefField) => `pf-${f.key}`)
                }
                .width('100%')
              }
              .width('100%')
              .constraintSize({ maxHeight: this.prefsScrollMaxVp })
              .edgeEffect(EdgeEffect.Fade)
              .scrollBar(BarState.Auto)

              Row({ space: 10 }) {
                Button('取消')
                  .fontSize(14)
                  .height(40)
                  .layoutWeight(1)
                  .backgroundColor($r('app.color.page_bg'))
                  .fontColor($r('app.color.text_secondary'))
                  .onClick(() => {
                    this.prefsOpen = false;
                  })
                Button('保存')
                  .fontSize(14)
                  .height(40)
                  .layoutWeight(1)
                  .backgroundColor($r('app.color.accent'))
                  .onClick(() => {
                    this.savePrefs();
                  })
              }
              .width('100%')
              .margin({ top: 4 })
            }
            .width('86%')
            .constraintSize({ maxWidth: 480, maxHeight: '80%' })
            .padding({ left: 20, right: 20, top: 20, bottom: 20 })
            .backgroundColor($r('app.color.card_bg'))
            .borderRadius(16)
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
          .backgroundColor('rgba(0, 0, 0, 0.45)')
          .onClick(() => {
            this.prefsOpen = false;
          })
        }
      }
      .width('100%')
      .height('100%')
    }
    .title('图源管理')
    .backgroundColor($r('app.color.page_bg'))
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
