/**
 * 墨痕 Mohen - 源设置弹层（共享组件，v0.9.5 抽取自 SourceManagePage）
 * SourceManagePage 与 BrowsePage 插件子页共用，宿主不再各自内嵌副本。
 *
 * 用法：宿主持 @State prefsTargetId: number = -1，点击「设置」时赋值源 id；
 * @Link + @Watch 触发加载（prefsSchema → 无字段 toast 不弹层 → 有字段弹出）。
 * 弹层取消/保存后自置 targetId = -1（经 @Link 同步宿主复位，可再次打开同一源）。
 * 源名称由 SourceManager 按 id 现查（不依赖 @Prop 传值时序）。
 */

import { ChipGroup, ChipGroupItemOptions, ChipSize, display } from '@kit.ArkUI';
import { PrefField, PrefOption, PluginManager } from './PluginManager';
import { PrefsValue } from './PluginPrefsStore';
import { CatalogueSource } from '../source/CatalogueSource';
import { SourceManager } from '../source/SourceManager';
import { showToast } from '../common/Toast';

@Component
export struct SourcePrefsSheet {
  /** 目标源 id：<0 关闭；>=0 触发加载并打开 */
  @Link @Watch('onTargetChanged') targetId: number;
  @State open: boolean = false;
  @State fields: PrefField[] = [];
  @State values: string[] = [];
  @State targetName: string = '';
  /** 字段滚动区高度上限（vp，按屏幕高度自适应，小屏修复沿用 v0.8.2） */
  @State prefsScrollMaxVp: number = 320;
  private loading: boolean = false;

  private onTargetChanged(): void {
    if (this.targetId < 0) {
      this.open = false;
      return;
    }
    this.loadSchema();
  }

  private async loadSchema(): Promise<void> {
    if (this.loading) {
      return;
    }
    this.loading = true;
    const id: number = this.targetId;
    try {
      const fields: PrefField[] = await PluginManager.getPrefsSchema(id);
      const src: CatalogueSource | null = SourceManager.getSourceById(id);
      const name: string = src !== null ? src.getName() : `${id}`;
      if (fields.length === 0) {
        showToast(this.getUIContext(), `「${name}」暂无可配置项`);
        this.targetId = -1;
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
      this.targetName = name;
      this.fields = fields;
      this.values = values;
      const disp: display.Display = display.getDefaultDisplaySync();
      this.prefsScrollMaxVp = Math.floor(this.getUIContext().px2vp(disp.height) * 0.55);
      this.open = true;
    } catch (e) {
      showToast(this.getUIContext(), '加载源设置失败');
      this.targetId = -1;
      return;
    } finally {
      this.loading = false;
    }
  }

  private close(): void {
    this.open = false;
    this.targetId = -1;
  }

  /** select 字段 ChipGroup 选项 */
  private prefChipItems(i: number): ChipGroupItemOptions[] {
    const items: ChipGroupItemOptions[] = [];
    for (const opt of this.fields[i].options) {
      items.push({ label: { text: opt.label } });
    }
    return items;
  }

  /** select 字段选中下标（值不在选项中时默认第 0 项） */
  private prefSelectedIndexes(i: number): Array<number> {
    const options: PrefOption[] = this.fields[i].options;
    for (let k = 0; k < options.length; k++) {
      if (options[k].value === this.values[i]) {
        return [k];
      }
    }
    return [0];
  }

  /** 保存源设置（整表覆写） */
  private save(): void {
    const id: number = this.targetId;
    if (id < 0) {
      this.close();
      return;
    }
    const values: Record<string, PrefsValue> = {};
    for (let i = 0; i < this.fields.length; i++) {
      values[this.fields[i].key] = this.values[i];
    }
    PluginManager.savePrefsValues(id, values);
    showToast(this.getUIContext(), '已保存');
    this.close();
  }

  build() {
    if (this.open) {
      Column() {
        Column({ space: 14 }) {
          Text(`「${this.targetName}」设置`)
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
          Scroll() {
            Column({ space: 14 }) {
              ForEach(this.fields, (f: PrefField, i: number) => {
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
                    /** 有界容器直排（ChipGroup 在横向 Scroll 无限宽约束下高度塌陷，不可包 Scroll） */
                    ChipGroup({
                      items: this.prefChipItems(i),
                      itemStyle: {
                        size: ChipSize.SMALL,
                        backgroundColor: $r('app.color.chip_bg'),
                        selectedBackgroundColor: $r('app.color.accent'),
                        fontColor: $r('app.color.text_secondary'),
                        selectedFontColor: Color.White
                      },
                      selectedIndexes: this.prefSelectedIndexes(i),
                      multiple: false,
                      chipGroupSpace: { itemSpace: 8, startSpace: 0, endSpace: 0 },
                      chipGroupPadding: { top: 0, bottom: 0 },
                      onChange: (indexes: Array<number>): void => {
                        const idx: number = indexes.length > 0 ? indexes[0] : 0;
                        this.values[i] = f.options[idx].value;
                      }
                    })
                  } else {
                    TextInput({ text: this.values[i], placeholder: f.def !== '' ? f.def : f.title })
                      .fontSize(14)
                      .height(44)
                      .width('100%')
                      .backgroundColor($r('app.color.chip_bg'))
                      .borderRadius(12)
                      .type(f.type === 'password' ? InputType.Password : InputType.Normal)
                      .onChange((v: string) => {
                        this.values[i] = v;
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
              .backgroundColor($r('app.color.chip_bg'))
              .fontColor($r('app.color.text_secondary'))
              .onClick(() => {
                this.close();
              })
            Button('保存')
              .fontSize(14)
              .height(40)
              .layoutWeight(1)
              .backgroundColor($r('app.color.accent'))
              .onClick(() => {
                this.save();
              })
          }
          .width('100%')
          .margin({ top: 4 })
        }
        .width('86%')
        .constraintSize({ maxWidth: 480, maxHeight: '80%' })
        .padding({ left: 20, right: 20, top: 20, bottom: 20 })
        .backgroundColor($r('app.color.surface_translucent'))
        .backgroundBlurStyle(BlurStyle.COMPONENT_THICK)
        .borderRadius(20)
        .border({ width: 0.5, color: $r('app.color.surface_border') })
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .backgroundColor($r('app.color.scrim'))
      .onClick(() => {
        this.close();
      })
    }
  }
}
