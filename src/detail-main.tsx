import "./services/tauri-web-mock";
import { StrictMode } from "react";
import { createRoot } from "react-dom/client";
import { Toaster } from "@/components/ui/sonner";
import { DetailWindowApp } from "./workspace/DetailWindowApp";
import { resolveAppLocale, t } from "./i18n";
import { SettingsErrorBoundary } from "./settings/components/SettingsErrorBoundary";
import "./index.css";

const root = document.getElementById("root");
if (root) {
  // 兜底文案在用户设置加载前就要可用：i18n 表没有详情窗专用键，按系统语言二选一。
  const locale = resolveAppLocale("system");
  const zh = locale === "zh-CN";
  createRoot(root).render(
    <StrictMode>
      <SettingsErrorBoundary
        message={zh ? "已捕获详情窗口页面异常，主应用不会因此退出。请重试。" : "A detail window error was caught; the main app keeps running. Please retry."}
        retryLabel={t(locale, "settings.error.retry")}
        scope="detail-root"
        title={zh ? "详情窗口已进入兜底模式" : "Detail window entered fallback mode"}
      >
        <DetailWindowApp />
      </SettingsErrorBoundary>
      <Toaster duration={1400} position="top-center" />
    </StrictMode>,
  );
}
