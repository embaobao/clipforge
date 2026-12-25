/** 宽容器 Side-by-Side Diff 视图（@git-diff-view/react 动态分包）。
 *  仅宽屏 ≥720px 时加载；窄屏由 draft-diff.tsx 使用轻量 Unified 表格。 */
import { DiffModeEnum, DiffView } from "@git-diff-view/react";
import "@git-diff-view/react/styles/diff-view.css";
import { createTwoFilesPatch } from "diff";
import { useMemo } from "react";
import { useIsDarkTheme } from "./shiki-highlighter";

/** 宽屏双栏 Diff 视图入参。 */
export type DraftDiffViewProps = {
  baseline: string;
  draftContent: string;
};

/** 默认导出：宽屏 Side-by-Side 内容（由 DraftDiff 经 React.lazy 加载）。 */
export default function DraftDiffView({ baseline, draftContent }: DraftDiffViewProps) {
  const theme = useIsDarkTheme() ? "dark" : "light";
  const data = useMemo(() => {
    const patch = createTwoFilesPatch("original", "draft", baseline, draftContent);
    return {
      oldFile: { fileName: "original", content: baseline, fileLang: "text" },
      newFile: { fileName: "draft", content: draftContent, fileLang: "text" },
      hunks: [patch],
    };
  }, [baseline, draftContent]);

  return (
    <div className="diff-split-host" data-diff-view="side-by-side">
      <DiffView
        data={data}
        diffViewFontSize={12}
        diffViewHighlight={false}
        diffViewMode={DiffModeEnum.Split}
        diffViewTheme={theme}
        diffViewWrap
      />
    </div>
  );
}
