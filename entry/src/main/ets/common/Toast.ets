/**
 * 墨痕 Mohen - Toast 统一出口（清踩坑 #9 的「Function may throw exceptions」WARN）
 * showToast 在 UI 未就绪等场景可能抛 100001；全部调用点收敛到此处 try/catch 静默，
 * 调用方保持「错误分支 toast + 状态回退」模式不变。
 */

import { UIContext } from '@kit.ArkUI';

export function showToast(ui: UIContext, message: string): void {
  try {
    ui.getPromptAction().showToast({ message: message });
  } catch (e) {
    // UI 未就绪时静默：toast 属提示性反馈，失败无需上报
  }
}
