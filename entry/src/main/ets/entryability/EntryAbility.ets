/*
 * Copyright (c) 2026 Huawei Device Co., Ltd.
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

import { AbilityConstant, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { Database } from '../data/Database';
import { LocalEventBus, EVENT_APP_FOREGROUND } from '../common/EventBus';

const DOMAIN = 0x0000;

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    Database.getInstance().init(this.context).catch((err: BusinessError) => {
      hilog.error(DOMAIN, 'Mohen', 'Database init failed: %{public}s', err.message);
    });
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onCreate');
  }

  onDestroy(): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onDestroy');
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    // Main window is created, set main page for this ability
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onWindowStageCreate');

    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, 'testTag', 'Failed to load the content. Cause: %{public}s', JSON.stringify(err));
        return;
      }
      // PersistentStorage 须在 UI 实例初始化成功后（loadContent 回调内）注册：
      // 在 onCreate 等更早时机调用会「写路径正常、启动回填永不发生」——存量隐患一并修复
      PersistentStorage.persistProp('readerMode', 'webtoon');
      PersistentStorage.persistProp('readerOrientation', 'auto');
      PersistentStorage.persistProp('readerDirection', 'ltr');
      PersistentStorage.persistProp('appTheme', 'system');
      PersistentStorage.persistProp('incognitoMode', false);
      // persistProp 内部同步回填磁盘值，此处读到的即持久化主题；随后立即应用
      // （setColorMode 须在页面加载完成后调用；COLOR_MODE_NOT_SET = 跟随系统）
      try {
        const theme = AppStorage.get<string>('appTheme');
        let mode = ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET;
        if (theme === 'light') {
          mode = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
        } else if (theme === 'dark') {
          mode = ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
        }
        this.context.getApplicationContext().setColorMode(mode);
        hilog.info(DOMAIN, 'Mohen', '主题已应用: %{public}s', theme ?? 'null');
      } catch (err) {
        hilog.error(DOMAIN, 'Mohen', '主题应用失败: %{public}s', JSON.stringify(err));
      }
      hilog.info(DOMAIN, 'testTag', 'Succeeded in loading the content.');
    });
  }

  onWindowStageDestroy(): void {
    // Main window is destroyed, release UI related resources
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onWindowStageDestroy');
  }

  onForeground(): void {
    // Ability has brought to foreground
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onForeground');
    // 前台触发自动检查更新（冷启动也会广播：Index 监听器此时已注册；
    // 极早期广播的边界由 Index.aboutToAppear 内的兜底检查覆盖）
    LocalEventBus.emit(EVENT_APP_FOREGROUND);
  }

  onBackground(): void {
    // Ability has back to background
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onBackground');
  }
}