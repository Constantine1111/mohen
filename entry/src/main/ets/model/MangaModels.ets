/**
 * 墨痕 Mohen - 领域模型层
 * 从 Mihon 的 SQLDelight schema (manga.sq / chapter.sq / category.sq / history.sq) 移植。
 * 字段命名保留 remote_/user_/state_ 前缀约定，与上游对齐，便于后续做备份格式兼容。
 */

export enum MangaStatus {
  UNKNOWN = 0,
  ONGOING = 1,
  COMPLETED = 2,
  LICENSED = 3,
  PUBLISHING_FINISHED = 4,
  CANCELLED = 5,
  ON_HIATUS = 6
}

export enum UpdateStrategy {
  ALWAYS_UPDATE = 0,
  ONLY_FETCH_ONCE = 1
}

export class Manga {
  id: number = 0;
  sourceId: number = 0;
  url: string = '';
  title: string = '';
  author: string = '';
  artist: string = '';
  description: string = '';
  genre: string = '[]';
  status: number = MangaStatus.UNKNOWN;
  coverUrl: string = '';
  updateStrategy: number = UpdateStrategy.ALWAYS_UPDATE;
  favorite: boolean = false;
  favoriteAt: number = 0;
  notes: string = '';
  initialized: boolean = false;
  chapterCount: number = 0;
}

export class Chapter {
  id: number = 0;
  mangaId: number = 0;
  url: string = '';
  name: string = '';
  scanlator: string = '';
  chapterNumber: number = 0;
  dateUpload: number = 0;
  order: number = 0;
  read: boolean = false;
  bookmark: boolean = false;
  lastPageRead: number = 0;
  dateFetch: number = 0;
}

export class Category {
  id: number = 0;
  name: string = '';
  sortOrder: number = 0;
  flags: number = 0;
}

export class HistoryItem {
  historyId: number = 0;
  mangaId: number = 0;
  sourceId: number = 0;
  mangaTitle: string = '';
  coverUrl: string = '';
  chapterId: number = 0;
  chapterName: string = '';
  readAt: number = 0;
  readDuration: number = 0;
}

export function mangaStatusToLabel(status: number): string {
  switch (status) {
    case MangaStatus.ONGOING:
      return '连载中';
    case MangaStatus.COMPLETED:
      return '已完结';
    case MangaStatus.LICENSED:
      return '已授权';
    case MangaStatus.PUBLISHING_FINISHED:
      return '出版完毕';
    case MangaStatus.CANCELLED:
      return '已取消';
    case MangaStatus.ON_HIATUS:
      return '休刊中';
    default:
      return '未知';
  }
}
