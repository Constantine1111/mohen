/**
 * 墨痕 Mohen - WebDAV 服务器配置持久化（v0.13）
 * {filesDir}/webdav_servers.json = [{ id, name, url, username, password, rootPath }]
 * 与插件 registry 同款 fileIo JSON 模式，零三方依赖。
 * id 固定段 900002 起（避开本地源 900001 与插件 100201+）。
 */

import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG: string = 'MohenWebDAV';

/** 一个 WebDAV 服务器配置 */
export class WebDAVServer {
  /** 稳定 id（900002 起，分配后不回退） */
  id: number = 0;
  name: string = '';
  /** 服务器根地址，如 https://dav.example.com/remote.php/dav/files/user */
  url: string = '';
  username: string = '';
  password: string = '';
  /** 漫画根目录（相对 url），默认空串 = url 本身 */
  rootPath: string = '';

  constructor(id: number = 0, name: string = '', url: string = '',
    username: string = '', password: string = '', rootPath: string = '') {
    this.id = id;
    this.name = name;
    this.url = url;
    this.username = username;
    this.password = password;
    this.rootPath = rootPath;
  }
}

/** id 高水位载体 */
class WaterFile {
  value: number = 0;
}

export class WebDAVStore {
  private static dirOf(ctx: common.Context): string {
    return `${ctx.filesDir}/webdav`;
  }

  private static pathOf(ctx: common.Context): string {
    return `${WebDAVStore.dirOf(ctx)}/servers.json`;
  }

  private static waterPath(ctx: common.Context): string {
    return `${WebDAVStore.dirOf(ctx)}/id_water.json`;
  }

  private static ensureDir(ctx: common.Context): void {
    try {
      const dir: string = WebDAVStore.dirOf(ctx);
      if (!fileIo.accessSync(dir)) {
        fileIo.mkdirSync(dir, true);
      }
    } catch (e) {
      // 目录已存在或创建失败由后续读写兜底
    }
  }

  public static load(ctx: common.Context): WebDAVServer[] {
    const path: string = WebDAVStore.pathOf(ctx);
    try {
      if (!fileIo.accessSync(path)) {
        return [];
      }
      const arr: object[] = JSON.parse(fileIo.readTextSync(path)) as object[];
      if (!Array.isArray(arr)) {
        return [];
      }
      const out: WebDAVServer[] = [];
      for (const item of arr) {
        const rec: Record<string, Object> = item as Record<string, Object>;
        const name: Object | undefined = rec['name'];
        const url: Object | undefined = rec['url'];
        const id: Object | undefined = rec['id'];
        if (typeof name === 'string' && name !== '' &&
          typeof url === 'string' && url !== '' && typeof id === 'number') {
          out.push(new WebDAVServer(
            id, name, url,
            typeof rec['username'] === 'string' ? rec['username'] as string : '',
            typeof rec['password'] === 'string' ? rec['password'] as string : '',
            typeof rec['rootPath'] === 'string' ? rec['rootPath'] as string : ''));
        }
      }
      return out;
    } catch (e) {
      hilog.warn(0x0000, TAG, `load failed: ${(e as Error).message}`);
      return [];
    }
  }

  public static save(ctx: common.Context, servers: WebDAVServer[]): void {
    WebDAVStore.ensureDir(ctx);
    const f: fileIo.File = fileIo.openSync(WebDAVStore.pathOf(ctx),
      fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
    try {
      fileIo.writeSync(f.fd, JSON.stringify(servers));
    } finally {
      fileIo.closeSync(f);
    }
  }

  /** 分配稳定 id（900002 起；只增不减，防删除后复用串档） */
  public static nextId(ctx: common.Context): number {
    const p: string = WebDAVStore.waterPath(ctx);
    let water: number = 900001;
    try {
      if (fileIo.accessSync(p)) {
        const doc: Record<string, Object> = JSON.parse(fileIo.readTextSync(p)) as Record<string, Object>;
        const v: Object | undefined = doc['value'];
        if (typeof v === 'number' && v >= 900001) {
          water = v;
        }
      }
    } catch (e) {
      // 损坏按起点兜底
    }
    water++;
    WebDAVStore.ensureDir(ctx);
    const f: fileIo.File = fileIo.openSync(p,
      fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
    try {
      const w: WaterFile = new WaterFile();
      w.value = water;
      fileIo.writeSync(f.fd, JSON.stringify(w));
    } finally {
      fileIo.closeSync(f);
    }
    return water;
  }
}
