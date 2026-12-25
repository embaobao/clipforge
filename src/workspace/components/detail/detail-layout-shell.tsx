/** 详情工作区布局外壳：顶栏、可选可收起左栏（窄窗自动隐藏不挤占正文）、主区唯一滚动容器与底栏。
 *  切条/切态不再 key 强制卸载：通过 data-detail-mode / data-switch / data-dir 属性 + 重启 CSS 动画实现过渡。 */
import { useEffect, useRef, useState, type ReactNode } from "react";
import { isEditableTarget, type DetailMode } from "./detail-state";

/** 详情布局外壳入参：各区域节点由上层编排传入。 */
export type DetailLayoutShellProps = {
  clipId: string;
  mode: DetailMode;
  switchKind: "clip" | "state";
  switchDir: "" | "prev" | "next";
  topBar: ReactNode;
  contextBar?: ReactNode;
  sidebar?: ReactNode;
  sidebarOpen?: boolean;
  onToggleSidebar?: () => void;
  bottomBar: ReactNode;
  onDoubleClick?: () => void;
  children: ReactNode;
};

/** 宽窗阈值：≥720px 才展示左栏，窄窗（主面板 420px）自动让正文占满。 */
const SIDEBAR_MIN_WIDTH = 720;

export function DetailLayoutShell({
  clipId,
  mode,
  switchKind,
  switchDir,
  topBar,
  contextBar,
  sidebar,
  sidebarOpen = true,
  onToggleSidebar,
  bottomBar,
  onDoubleClick,
  children,
}: DetailLayoutShellProps) {
  const rootRef = useRef<HTMLDivElement>(null);
  const stateRef = useRef<HTMLDivElement>(null);
  const [wide, setWide] = useState(false);

  useEffect(() => {
    const element = rootRef.current;
    if (!element) return;
    const measure = () => setWide(element.clientWidth >= SIDEBAR_MIN_WIDTH);
    measure();
    if (typeof ResizeObserver === "undefined") {
      window.addEventListener("resize", measure);
      return () => window.removeEventListener("resize", measure);
    }
    const observer = new ResizeObserver(measure);
    observer.observe(element);
    return () => observer.disconnect();
  }, []);

  // ⌘\ 切换左栏（仅左栏存在时响应）；输入目标内让位，避免干扰编辑器。
  useEffect(() => {
    if (!onToggleSidebar) return;
    const onKeyDown = (event: KeyboardEvent) => {
      if ((event.metaKey || event.ctrlKey) && event.key === "\\" && !isEditableTarget(event.target)) {
        event.preventDefault();
        event.stopPropagation();
        onToggleSidebar();
      }
    };
    window.addEventListener("keydown", onKeyDown, true);
    return () => window.removeEventListener("keydown", onKeyDown, true);
  }, [onToggleSidebar]);

  // 无强制卸载前提下重播 CSS 过渡：移除类名 → 读取布局强制重排 → 重新加回（仅 transform/opacity）。
  useEffect(() => {
    const element = stateRef.current;
    if (!element) return;
    element.classList.remove("detail-state-in");
    void element.offsetWidth;
    element.classList.add("detail-state-in");
  }, [clipId, mode, switchKind]);

  const showSidebar = Boolean(sidebar) && wide && sidebarOpen;

  return (
    <div className="flex h-full min-h-0 flex-col" ref={rootRef}>
      {topBar}
      {contextBar}
      <div className="flex min-h-0 flex-1">
        {showSidebar ? (
          <aside
            aria-label="筛选上下文"
            className="w-52 shrink-0 overflow-y-auto border-r border-black/[0.05] px-2 py-3 dark:border-white/[0.07]"
            data-detail-sidebar
          >
            {sidebar}
          </aside>
        ) : null}
        <div
          className="detail-state-in flex min-h-0 min-w-0 flex-1 flex-col overflow-y-auto px-4 py-3"
          data-detail-mode={mode}
          data-dir={switchDir}
          data-switch={switchKind}
          onDoubleClick={onDoubleClick}
          ref={stateRef}
        >
          {children}
        </div>
      </div>
      {bottomBar}
    </div>
  );
}
