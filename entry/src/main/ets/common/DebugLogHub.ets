/**
 * 墨痕 Mohen - 调试日志中枢（插件调试器，v0.6）
 * 对应 Legado 调试器的日志通道：环形缓冲保存最近 N 条调试日志
 * （时间/级别/标签/内容），LocalEventBus 推送 UI 实时刷新，hilog 同步镜像。
 * JSRuntimeHub 埋点（invoke/http/桥日志）与插件 mochen.log 全部汇入此处。
 *
 * 级别约定：D=运行时调用埋点  I=关键节点  W=警告/重试  E=错误  JS=插件日志
 */

import { hilog } from '@kit.PerformanceAnalysisKit';
import { LocalEventBus, EVENT_DEBUG_LOG } from './EventBus';

const DBG_TAG: string = 'MohenDebug';
/** 环形缓冲容量（超出丢弃最旧） */
const DBG_CAPACITY: number = 800;
/** 单条日志截断长度（防 HTML 响应体刷屏） */
const DBG_MAX_LEN: number = 2000;

/** 单条调试日志 */
export class DebugLogEntry {
  seq: number = 0;
  time: number = 0;
  level: string = 'I';
  tag: string = '';
  msg: string = '';
}

export class DebugLogHub {
  private static buffer: DebugLogEntry[] = [];
  private static seqCounter: number = 0;

  public static log(level: string, tag: string, msg: string): void {
    const entry: DebugLogEntry = new DebugLogEntry();
    DebugLogHub.seqCounter += 1;
    entry.seq = DebugLogHub.seqCounter;
    entry.time = Date.now();
    entry.level = level;
    entry.tag = tag;
    entry.msg = msg.length > DBG_MAX_LEN ? `${msg.substring(0, DBG_MAX_LEN)}…` : msg;
    DebugLogHub.buffer.push(entry);
    if (DebugLogHub.buffer.length > DBG_CAPACITY) {
      DebugLogHub.buffer.splice(0, DebugLogHub.buffer.length - DBG_CAPACITY);
    }
    // hilog 镜像（保留 hdc 拉日志的排查手段）
    if (level === 'E') {
      hilog.error(0x0000, DBG_TAG, `[${tag}] ${entry.msg}`);
    } else if (level === 'W') {
      hilog.warn(0x0000, DBG_TAG, `[${tag}] ${entry.msg}`);
    } else {
      hilog.info(0x0000, DBG_TAG, `[${tag}] ${entry.msg}`);
    }
    LocalEventBus.emit(EVENT_DEBUG_LOG);
  }

  /** 当前缓冲快照（新数组，可直接喂 @State） */
  public static getEntries(): DebugLogEntry[] {
    return DebugLogHub.buffer.slice();
  }

  public static size(): number {
    return DebugLogHub.buffer.length;
  }

  public static clear(): void {
    DebugLogHub.buffer = [];
    LocalEventBus.emit(EVENT_DEBUG_LOG);
  }
}
