/**
 * 墨痕 Mohen - 下载领域模型（v0.10）
 * 对应 Mihon 的 Download/DownloadChapter 状态机，落库为 download 表。
 * 设计定稿见 DEVLOG「v0.10 下载管理 + 本地源设计定稿」。
 */

/** 下载任务状态（download.state 落库字符串） */
export class DownloadState {
  static readonly QUEUED: string = 'queued';
  static readonly DOWNLOADING: string = 'downloading';
  static readonly PAUSED: string = 'paused';
  static readonly FAILED: string = 'failed';
  static readonly DONE: string = 'done';
}

/** 下载任务（一章一行；取消即删行）
 *  @Observed：队列页行子组件 @ObjectLink 精确刷新（章字段就地变更，组件零重建） */
@Observed
export class DownloadTask {
  id: number = 0;
  chapterId: number = 0;
  mangaId: number = 0;
  state: string = DownloadState.QUEUED;
  pagesTotal: number = 0;
  pagesDone: number = 0;
  /** 相对 filesDir/downloads 的作品目录名（排队时定死，跨章复用） */
  mangaDir: string = '';
  /** 相对 filesDir/downloads 的章节目录全路径（done 时写入） */
  relPath: string = '';
  error: string = '';
  createdAt: number = 0;
  updatedAt: number = 0;
}

/** 队列页视图行（download JOIN chapter/manga；v0.10 Phase B） */
@Observed
export class DownloadQueueItem extends DownloadTask {
  chapterName: string = '';
  chapterOrder: number = 0;
  mangaTitle: string = '';
}
