/** DetailPreview 对外聚合入口（S2 拆分后保留原有全部导出，外部 import 零破坏）。
 *  子模块按职责拆分：Markdown / JSON·Smart / 图片·文件 / HTML·链接。 */
export { MarkdownPreview } from "./detail/preview-markdown";
export { JsonPreview, SmartFormatPanel, TruncatedPre } from "./detail/preview-json-smart";
export { AvailableFormatsRow, FileListPreview, ImageFilePreview } from "./detail/preview-media-file";
export { HtmlPreview, LinkPreview } from "./detail/preview-html-link";
