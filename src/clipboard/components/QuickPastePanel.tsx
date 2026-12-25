/** 快速粘贴主列表面板：ClipboardRow 虚拟列表 + 空格预览卡 + 右键菜单与多选动作。 */
import { useCallback, useState } from "react";
import type { MouseEvent } from "react";

import type { ClipItem, PanelDensity } from "../../App";
import type { PasteMode } from "../../clipboard/clip-model";
import type { FilePathStatus } from "../../services/clipboard";
import type { TranslationKey } from "../../i18n";
import { logAppError } from "../panel-shared";
import { navigateWorkspaceDetail, openDetailWindowOrFallback } from "../../routes/workspace-router";
import { ClipContextMenu } from "./ClipContextMenu";
import { ClipboardEmptyState } from "./ClipboardEmptyState";
import { ClipboardRow } from "./ClipboardRow";
import { QuickPreviewCard } from "./QuickPreviewCard";
import { VirtualList } from "./VirtualList";



export type QuickPastePanelProps = {
  activeId: string | null;
  autoScroll: boolean;
  clips: ClipItem[];
  copiedId: string | null;
  emptySummary: string | null;
  filePathStatuses: Record<string, FilePathStatus>;
  hasMore: boolean;
  isLoadingMore: boolean;
  multiSelectMode: boolean;
  onFavorite: (item: ClipItem) => void;
  onFavoriteSelected: () => void;
  onLoadMore: () => void;
  onScrollTopChange?: (scrollTop: number) => void;
  restoreScroll?: { top: number; token: string } | null;

  onOpenAggregate: () => void;
  onPointerActive: () => void;
  onPaste: (item: ClipItem, source?: string) => void;
  onCopySelected: () => void;
  onCopyMode: (item: ClipItem, mode: PasteMode) => void;
  onOcrExtract: (item: ClipItem) => void;
  onDelete: (item: ClipItem) => void;
  onDeleteSelected: () => void;
  onSelect: (item: ClipItem) => void;
  onStartMultiSelect: (id: string) => void;
  onToggleSelected: (id: string) => void;
  onClearSelection: () => void;
  selectedIds: Set<string>;
  limit: number;
  activeGroupStart: number;
  onActiveGroupChange: (groupStart: number) => void;
  groupScrollTarget: number | null;
  density?: PanelDensity;
  quickPreviewOpen: boolean;
  onToggleQuickPreview: () => void;
  tr: (key: TranslationKey, params?: Record<string, string | number>) => string;
};

export function QuickPastePanel({
  activeId,
  autoScroll,
  clips,
  copiedId,
  emptySummary,
  filePathStatuses,
  hasMore,
  isLoadingMore,
  multiSelectMode,
  onFavorite,
  onFavoriteSelected,
  onLoadMore,
  onScrollTopChange,
  restoreScroll,

  onOpenAggregate,
  onPointerActive,
  onPaste,
  onCopySelected,
  onCopyMode,
  onOcrExtract,
  onDelete,
  onDeleteSelected,
  onSelect,
  onStartMultiSelect,
  onToggleSelected,
  onClearSelection,
  selectedIds,
  activeGroupStart,
  onActiveGroupChange,
  groupScrollTarget,
  density,
  quickPreviewOpen,
  onToggleQuickPreview,
  tr,
}: QuickPastePanelProps) {
  const [contextMenu, setContextMenu] = useState<{ item: ClipItem; x: number; y: number } | null>(null);
  const closeContextMenu = useCallback(() => setContextMenu(null), []);
  const openContextMenu = useCallback((event: MouseEvent<HTMLElement>, item: ClipItem) => {
    event.preventDefault();
    event.stopPropagation();
    onSelect(item);
    const menuWidth = 204;
    const menuHeight = multiSelectMode && selectedIds.has(item.id) ? 190 : 332;
    setContextMenu({
      item,
      x: Math.min(event.clientX, Math.max(8, window.innerWidth - menuWidth - 8)),
      y: Math.min(event.clientY, Math.max(8, window.innerHeight - menuHeight - 8)),
    });
  }, [multiSelectMode, onSelect, selectedIds]);

  if (!clips.length) {
    return (
      <ClipboardEmptyState
        emptySummary={emptySummary}
        tr={tr}
        variant="history"
      />
    );
  }

  const selectedItem = clips.find((clip) => clip.id === activeId) ?? clips[0];

  return (
    // h-full 而非 flex-1：父级（App 的 section）是 block 不是 flex，flex-1 不生效会让
    // 列表高度随内容长到 3026px、overflow-auto 永不出现（表现就是「不能滚动」）。
    // h-full 对齐 detail/aggregate 表面的既有写法，沿 grid minmax(0,1fr) 行高向下传递。
    <section className="flex h-full min-h-0 flex-col">
      <div className="flex min-h-0 flex-1 flex-col" onPointerDown={onPointerActive}>
        {quickPreviewOpen && selectedItem ? (
          <QuickPreviewCard
            item={selectedItem}
            onClose={onToggleQuickPreview}
            onCopyPlain={(item) => onCopyMode(item, "plain")}
            onFavorite={onFavorite}
            onPaste={onPaste}
          />
        ) : null}
        <VirtualList
          activeId={activeId}
          autoScroll={autoScroll}
          className="flex-1"
          hasMore={hasMore}
          isLoadingMore={isLoadingMore}
          itemHeight={density === "comfortable" ? 44 : density === "dense" ? 34 : 40}
          items={clips}
          onEndReached={onLoadMore}
          groupSize={10}
          onActiveGroupChange={onActiveGroupChange}
          scrollToGroupStart={groupScrollTarget}
          onScrollTopChange={onScrollTopChange}
          restoreScroll={restoreScroll}
          renderItem={(item, index) => (
            <ClipboardRow
              activeGroupStart={activeGroupStart}
              activeId={activeId}
              copiedId={copiedId}
              density={density}
              filePathStatuses={filePathStatuses}
              index={index}
              item={item}
              key={item.id}
              multiSelectMode={multiSelectMode}
              onFavorite={onFavorite}
              onOpenDetail={(item) => {
                const contextItems = clips.slice(0, 20).map((c) => ({
                  id: c.id,
                  title: c.analysis?.title || c.plainText || c.content.slice(0, 60) || c.id,
                  payloadKind: c.payloadKind,
                }));
                void openDetailWindowOrFallback(item.id, contextItems, false);
              }}
              onOpenContextMenu={openContextMenu}
              onPaste={onPaste}
              onSelect={onSelect}
              onStartMultiSelect={onStartMultiSelect}
              onToggleSelected={onToggleSelected}
              selectedIds={selectedIds}
              tr={tr}
            />
          )}
        />
        {contextMenu ? (
          <ClipContextMenu
            item={contextMenu.item}
            multiSelectMode={multiSelectMode && selectedIds.has(contextMenu.item.id)}
            onClose={closeContextMenu}
            onFavorite={onFavorite}
            onFavoriteSelected={onFavoriteSelected}
            onDelete={() => onDelete(contextMenu.item)}
            onDeleteSelected={onDeleteSelected}
            onOpenAggregate={onOpenAggregate}
            onPaste={onPaste}
            onCopyMode={(mode) => onCopyMode(contextMenu.item, mode)}
            onOcrExtract={onOcrExtract}
            onCopySelected={onCopySelected}
            onStartMultiSelect={multiSelectMode ? onToggleSelected : onStartMultiSelect}
            onClearSelection={onClearSelection}
            onOpenDetail={() => {
              logAppError("info", "context-menu-detail", {
                id: contextMenu.item.id,
                hasUrl: Boolean(contextMenu.item.analysis.url),
                hasAttachment: Boolean(contextMenu.item.analysis.attachment),
              });
              void navigateWorkspaceDetail(contextMenu.item.id);
            }}
            selectedCount={clips.filter((item) => selectedIds.has(item.id)).length}
            tr={tr}
            x={contextMenu.x}
            y={contextMenu.y}
          />
        ) : null}
      </div>
    </section>
  );
}
