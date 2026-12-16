/**
 * 墨痕 Mohen - CBZ / ZIP 漫画导入（v0.13）
 * CBZ 本质就是 ZIP，系统 zlib.decompressFile 直接支持：
 * 1. 用户经 DocumentViewPicker 选 .cbz/.zip（免权限）
 * 2. 复制进沙箱 cache 并改名为 .zip（decompressFile 强制 .zip 后缀）
 * 3. 解压到 cache/archive_{时间戳}/（沙箱路径，outFile 须已存在）
 * 4. 调 LocalImportService.importFromExtracted 走同款结构判定落盘到 downloads
 * 5. 清理临时 zip 与解压目录（无论成功失败）
 * 中文文件名需 UTF-8 编码（zlib 约定）；路径穿越由系统 API 拦截。
 */

import { fileIo, picker } from '@kit.CoreFileKit';
import { zlib } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { LocalImportResult, LocalImportService } from './LocalImportService';

const TAG: string = 'MohenArchive';
/** 复制缓冲 1MB */
const COPY_BUF_SIZE: number = 1024 * 1024;

export class ArchiveImportService {
  /**
   * 选一个 .cbz/.zip 导入。返回空数组=用户取消；无图片抛用户可读 Error。
   */
  static async importArchive(filesDir: string,
    onProgress: (label: string) => void): Promise<LocalImportResult[]> {
    const options: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
    options.maxSelectNumber = 1;
    options.fileSuffixFilters = ['.cbz', '.zip'];
    const docPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker();
    const uris: string[] = await docPicker.select(options);
    if (uris.length === 0) {
      return [];
    }
    const uri: string = uris[0];
    const rawName: string = ArchiveImportService.titleFromUri(uri);
    const title: string = ArchiveImportService.sanitizeTitle(rawName);
    const cacheDir: string = `${filesDir}/archive_tmp`;
    const stamp: number = Date.now();
    const zipPath: string = `${cacheDir}/import_${stamp}.zip`;
    const outDir: string = `${cacheDir}/out_${stamp}`;
    try {
      fileIo.mkdirSync(cacheDir, true);
      fileIo.mkdirSync(outDir, true);
      onProgress('正在复制压缩包…');
      ArchiveImportService.copyFile(uri, zipPath);
      onProgress('正在解压…');
      await zlib.decompressFile(zipPath, outDir);
      const results: LocalImportResult[] = await LocalImportService.importFromExtracted(
        outDir, title, filesDir, onProgress);
      return results;
    } catch (e) {
      const err = e as BusinessError;
      const msg: string = err.message ?? '未知错误';
      hilog.warn(0x0000, TAG, `import failed: ${msg}`);
      throw new Error(`导入失败: ${msg}`);
    } finally {
      // 清理临时文件（尽力而为）
      ArchiveImportService.removeFile(zipPath);
      ArchiveImportService.removeTree(outDir);
    }
  }

  /** 复制文件（URI → 沙箱；fd 读写兜底，兼容 picker 返回的 file://docs URI） */
  private static copyFile(src: string, dst: string): void {
    try {
      fileIo.copyFileSync(src, dst);
      return;
    } catch (e) {
      // 落 fd 兜底
    }
    const s: fileIo.File = fileIo.openSync(src, fileIo.OpenMode.READ_ONLY);
    try {
      const d: fileIo.File = fileIo.openSync(dst,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      try {
        const buf: ArrayBuffer = new ArrayBuffer(COPY_BUF_SIZE);
        let n: number = fileIo.readSync(s.fd, buf);
        while (n > 0) {
          fileIo.writeSync(d.fd, buf.slice(0, n));
          n = fileIo.readSync(s.fd, buf);
        }
      } finally {
        try {
          fileIo.closeSync(d);
        } catch (e2) {
          // 随进程释放
        }
      }
    } finally {
      try {
        fileIo.closeSync(s);
      } catch (e1) {
        // 随进程释放
      }
    }
  }

  private static removeFile(path: string): void {
    try {
      if (fileIo.accessSync(path)) {
        fileIo.unlinkSync(path);
      }
    } catch (e) {
      // 尽力清理
    }
  }

  private static removeTree(path: string): void {
    try {
      if (!fileIo.accessSync(path)) {
        return;
      }
      for (const name of fileIo.listFileSync(path)) {
        const full: string = `${path}/${name}`;
        try {
          const st: fileIo.Stat = fileIo.statSync(full);
          if (st.isDirectory()) {
            ArchiveImportService.removeTree(full);
          } else {
            fileIo.unlinkSync(full);
          }
        } catch (e) {
          // 尽力清理
        }
      }
      fileIo.rmdirSync(path);
    } catch (e) {
      // 尽力清理
    }
  }

  private static titleFromUri(uri: string): string {
    const seg: string = uri.substring(uri.lastIndexOf('/') + 1);
    try {
      return decodeURIComponent(seg);
    } catch (e) {
      return seg;
    }
  }

  private static sanitizeTitle(raw: string): string {
    let base: string = raw.replace(/\.(cbz|zip)$/i, '');
    base = base.replace(/[\\/:*?"<>|]/g, '_').trim();
    while (base.startsWith('.')) {
      base = base.substring(1);
    }
    if (base.length > 80) {
      base = base.substring(0, 80);
    }
    return base === '' ? '导入漫画' : base;
  }
}
