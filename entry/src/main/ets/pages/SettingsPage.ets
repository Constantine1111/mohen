/**
 * 墨痕 Mohen - 设置/我的页
 * 对应 Mihon 的 MoreScreen：图源管理、阅读器默认设置、备份恢复、关于。
 */

import { bundleManager } from '@kit.AbilityKit';
import { BackupService } from '../common/BackupService';
import { SourceManager } from '../source/SourceManager';
import { showToast } from '../common/Toast';
import { GlassModal } from '../components/Glass';
import { LocalEventBus, EVENT_SHOW_ONBOARDING } from '../common/EventBus';

interface SettingEntry {
  title: string;
  subtitle: string;
}

@Component
export struct SettingsPage {
  @Consume('navPathStack') navPathStack: NavPathStack;
  @State versionName: string = '';
  @State sourceCount: number = 0;
  @State readerMode: string = 'webtoon';
  @State readerSettingsVisible: boolean = false;
  @State aboutVisible: boolean = false;
  @State backupVisible: boolean = false;
  @State backupBusy: boolean = false;

  aboutToAppear(): void {
    this.sourceCount = SourceManager.getSources().length;
    const stored = AppStorage.get<string>('readerMode');
    if (typeof stored === 'string' && stored !== '') {
      this.readerMode = stored;
    }
    try {
      const info = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      this.versionName = info.versionName;
    } catch (e) {
      this.versionName = '';
    }
  }

  private showWipToast(): void {
    showToast(this.getUIContext(), '该功能正在开发中');
  }

  /** 切换默认阅读模式（AppStorage 全局生效，阅读器 @StorageLink 同步） */
  private setReaderMode(mode: string): void {
    this.readerMode = mode;
    AppStorage.setOrCreate('readerMode', mode);
  }

  private readerModeLabel(mode: string): string {
    if (mode === 'paged') {
      return '横向翻页';
    }
    if (mode === 'vertical') {
      return '垂直翻页';
    }
    return '纵向滚动';
  }

  build() {
    Stack() {
      Column() {
        this.headerBuilder()
        this.bodyBuilder()
      }
      .width('100%')
      .height('100%')
      .constraintSize({ maxWidth: 720 })

      if (this.readerSettingsVisible) {
        this.readerSettingsBuilder()
      }
      if (this.backupVisible) {
        this.backupBuilder()
      }
      if (this.aboutVisible) {
        this.aboutBuilder()
      }
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  bodyBuilder() {
    Scroll() {
      Column({ space: 10 }) {
        this.settingRowBuilder({
          title: '图源管理',
          subtitle: `已启用 ${this.sourceCount} 个图源`
        }, (): void => {
          this.navPathStack.pushPathByName('sourceManage', '');
        })

        this.settingRowBuilder({
          title: '阅读器设置',
          subtitle: `默认模式：${this.readerModeLabel(this.readerMode)}`
        }, (): void => {
          this.readerSettingsVisible = true;
        })

        this.settingRowBuilder({ title: '外观主题', subtitle: '跟随系统' }, (): void => {
          this.showWipToast();
        })
        this.settingRowBuilder({ title: '备份与恢复', subtitle: 'JSON 备份导入导出' }, (): void => {
          this.backupVisible = true;
        })
        this.settingRowBuilder({ title: '下载管理', subtitle: '离线下载队列与已下载章节' }, (): void => {
          this.navPathStack.pushPathByName('downloadQueue', '');
        })

        Divider()
          .color($r('app.color.divider'))
          .margin({ top: 6, bottom: 6 })

        this.settingRowBuilder({
          title: '关于墨痕',
          subtitle: this.versionName === '' ? '墨痕 Mohen' : `版本 ${this.versionName}`
        }, (): void => {
          this.aboutVisible = true;
        })
      }
      .width('100%')
      .padding({ left: 16, right: 16, bottom: 24 })
      .alignItems(HorizontalAlign.Start)
    }
    .scrollBar(BarState.Off)
    .width('100%')
    .height('100%')
  }

  @Builder
  settingRowBuilder(entry: SettingEntry, onTap: () => void) {
    Row() {
      Column({ space: 3 }) {
        Text(entry.title)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
        if (entry.subtitle !== '') {
          Text(entry.subtitle)
            .fontSize(12)
            .fontColor($r('app.color.text_secondary'))
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Text('›')
        .fontSize(18)
        .fontColor($r('app.color.text_secondary'))
    }
    .width('100%')
    .backgroundColor($r('app.color.surface_translucent'))
    .backgroundBlurStyle(BlurStyle.COMPONENT_THICK)
    .borderRadius(16)
    .border({ width: 0.5, color: $r('app.color.surface_border') })
    .shadow({
      radius: 10,
      color: $r('app.color.shadow_soft'),
      offsetX: 0,
      offsetY: 4
    })
    .padding(14)
    .onClick(() => {
      onTap();
    })
  }

  /** 阅读器默认设置弹层 */
  @Builder
  readerSettingsBuilder() {
    GlassModal({
      onClose: (): void => {
        this.readerSettingsVisible = false;
      }
    }) {
      Column({ space: 14 }) {
        Text('阅读器设置')
          .fontSize(17)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .alignSelf(ItemAlign.Start)

        Text('默认阅读模式')
          .fontSize(13)
          .fontColor($r('app.color.text_secondary'))
          .alignSelf(ItemAlign.Start)

        Row({ space: 10 }) {
          Button('纵向滚动')
            .height(38)
            .fontSize(14)
            .layoutWeight(1)
            .backgroundColor(this.readerMode === 'webtoon' ? $r('app.color.accent') : $r('app.color.chip_bg'))
            .fontColor(this.readerMode === 'webtoon' ? Color.White : $r('app.color.text_primary'))
            .onClick(() => {
              this.setReaderMode('webtoon');
            })
          Button('横向翻页')
            .height(38)
            .fontSize(14)
            .layoutWeight(1)
            .backgroundColor(this.readerMode === 'paged' ? $r('app.color.accent') : $r('app.color.chip_bg'))
            .fontColor(this.readerMode === 'paged' ? Color.White : $r('app.color.text_primary'))
            .onClick(() => {
              this.setReaderMode('paged');
            })
          Button('垂直翻页')
            .height(38)
            .fontSize(14)
            .layoutWeight(1)
            .backgroundColor(this.readerMode === 'vertical' ? $r('app.color.accent') : $r('app.color.chip_bg'))
            .fontColor(this.readerMode === 'vertical' ? Color.White : $r('app.color.text_primary'))
            .onClick(() => {
              this.setReaderMode('vertical');
            })
        }
        .width('100%')

        Button('完成')
          .height(38)
          .fontSize(14)
          .width('100%')
          .backgroundColor($r('app.color.chip_bg'))
          .fontColor($r('app.color.text_primary'))
          .onClick(() => {
            this.readerSettingsVisible = false;
          })
      }
      .width('100%')
    }
  }

  /** 备份/恢复弹层 */
  @Builder
  backupBuilder() {
    GlassModal({
      onClose: (): void => {
        this.backupVisible = false;
      }
    }) {
      Column({ space: 14 }) {
        Text('备份与恢复')
          .fontSize(17)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .alignSelf(ItemAlign.Start)
        Text('备份包含：收藏漫画、分类、阅读进度、历史。选择文件保存/读取位置。')
          .fontSize(12)
          .fontColor($r('app.color.text_secondary'))

        Button(this.backupBusy ? '处理中...' : '导出备份')
          .height(38)
          .fontSize(14)
          .width('100%')
          .enabled(!this.backupBusy)
          .backgroundColor($r('app.color.accent'))
          .fontColor(Color.White)
          .onClick(() => {
            this.runExport();
          })
        Button(this.backupBusy ? '处理中...' : '导入备份')
          .height(38)
          .fontSize(14)
          .width('100%')
          .enabled(!this.backupBusy)
          .backgroundColor($r('app.color.chip_bg'))
          .fontColor($r('app.color.text_primary'))
          .onClick(() => {
            this.runImport();
          })
        Button('关闭')
          .height(38)
          .fontSize(14)
          .width('100%')
          .backgroundColor($r('app.color.chip_bg'))
          .fontColor($r('app.color.text_secondary'))
          .onClick(() => {
            this.backupVisible = false;
          })
      }
      .width('100%')
    }
  }

  private async runExport(): Promise<void> {
    this.backupBusy = true;
    try {
      const ok: boolean = await BackupService.exportBackup();
      showToast(this.getUIContext(), ok ? '备份已导出' : '已取消');
      if (ok) {
        this.backupVisible = false;
      }
    } catch (e) {
      showToast(this.getUIContext(), '导出失败');
    } finally {
      this.backupBusy = false;
    }
  }

  private async runImport(): Promise<void> {
    this.backupBusy = true;
    try {
      const restored: number = await BackupService.importBackup();
      if (restored < 0) {
        showToast(this.getUIContext(), '已取消');
      } else {
        showToast(this.getUIContext(), `已恢复 ${restored} 部漫画`);
        this.backupVisible = false;
      }
    } catch (e) {
      showToast(this.getUIContext(), '导入失败，文件格式可能不正确');
    } finally {
      this.backupBusy = false;
    }
  }

  /** 关于弹层 */
  @Builder
  aboutBuilder() {
    GlassModal({
      onClose: (): void => {
        this.aboutVisible = false;
      }
    }) {
      Column({ space: 10 }) {
        Text('墨痕 Mohen')
          .fontSize(19)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
        Text(this.versionName === '' ? '' : `版本 ${this.versionName}`)
          .fontSize(13)
          .fontColor($r('app.color.text_secondary'))
        Divider()
          .color($r('app.color.divider'))
          .margin({ top: 6, bottom: 6 })
        Text('HarmonyOS 原生开放内容聚合阅读平台')
          .fontSize(13)
          .fontColor($r('app.color.text_secondary'))
        Text('灵感来源：Mihon / Legado（Apache-2.0）')
          .fontSize(13)
          .fontColor($r('app.color.text_secondary'))

        Button('查看新手引导')
          .height(38)
          .fontSize(14)
          .width('100%')
          .backgroundColor($r('app.color.chip_bg'))
          .fontColor($r('app.color.text_primary'))
          .margin({ top: 6 })
          .onClick(() => {
            this.aboutVisible = false;
            LocalEventBus.emit(EVENT_SHOW_ONBOARDING);
          })

        Button('关闭')
          .height(38)
          .fontSize(14)
          .width('100%')
          .backgroundColor($r('app.color.chip_bg'))
          .fontColor($r('app.color.text_primary'))
          .margin({ top: 6 })
          .onClick(() => {
            this.aboutVisible = false;
          })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Center)
    }
  }

  @Builder
  headerBuilder() {
    Row() {
      Text('我的')
        .fontSize(26)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary'))
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 16, bottom: 16 })
  }
}
