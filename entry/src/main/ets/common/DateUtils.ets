/**
 * 墨痕 Mohen - 时间格式化工具
 */

export function formatDate(ts: number): string {
  if (ts <= 0) {
    return '';
  }
  const d: Date = new Date(ts);
  const y: number = d.getFullYear();
  const mo: number = d.getMonth() + 1;
  const day: number = d.getDate();
  const moStr: string = mo < 10 ? `0${mo}` : `${mo}`;
  const dayStr: string = day < 10 ? `0${day}` : `${day}`;
  return `${y}-${moStr}-${dayStr}`;
}

export function formatDateTime(ts: number): string {
  if (ts <= 0) {
    return '';
  }
  const d: Date = new Date(ts);
  const h: number = d.getHours();
  const mi: number = d.getMinutes();
  const hStr: string = h < 10 ? `0${h}` : `${h}`;
  const miStr: string = mi < 10 ? `0${mi}` : `${mi}`;
  return `${formatDate(ts)} ${hStr}:${miStr}`;
}
