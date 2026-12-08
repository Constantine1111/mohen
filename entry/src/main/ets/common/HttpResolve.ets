/**
 * 墨痕 Mohen - 图片动态 DNS 路由规则（v0.9.1 哔咔图片修复）
 * 语义对齐 keiyoushi Picacomic.kt 的 ChannelDns：
 *   所有 host 以 hostSuffix 结尾的请求（含重定向跳转后的跨主机目标，
 *   如 storage-b.picacomic.com → img.picacomic.com）都固定连到 ip。
 * 原生侧经 rcp DynamicDnsRule 回调实现，SNI/Host 仍为域名，证书校验正常。
 */

/** 图片路由规则：hostSuffix 域名后缀（如 "picacomic.com"）+ 分流 IP */
export interface ImageResolveRule {
  hostSuffix: string;
  ip: string;
}
