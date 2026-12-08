//! 面板窗口定位与失焦状态机单测：覆盖来源策略、图钉默认态、隐藏清零防幻影复活与外部点击优先判定。

use super::*;

#[test]
fn panel_strategy_matches_trigger_source() {
    assert!(matches!(
        get_strategy_for_source("tray"),
        PanelPositionStrategy::TrayCenter
    ));
    assert!(matches!(
        get_strategy_for_source("shortcut"),
        PanelPositionStrategy::FollowCursor
    ));
    assert!(matches!(
        get_strategy_for_source("command"),
        PanelPositionStrategy::Center
    ));
    // 未知来源退回光标跟随（旧行为），不能因迁移变成 Center。
    assert!(matches!(
        get_strategy_for_source("dev-open"),
        PanelPositionStrategy::FollowCursor
    ));
}

#[test]
fn panel_pin_defaults_to_false() {
    assert!(!is_panel_pinned());
}

#[cfg(target_os = "macos")]
#[test]
fn cleared_shown_timestamp_disables_active_and_phantom_blur() {
    let now = 1_800_000_000_000i64;
    position::test_set_panel_timers(0, 0);
    assert!(!is_panel_shown_active());
    assert_eq!(panel_shown_elapsed_ms(now), i64::MAX);
    // 已主动隐藏时 resign_key 触发 Focused(false)，绝不能误判为幻影 blur 复活面板。
    assert_eq!(is_phantom_blur(now), Some(false));
}

#[cfg(target_os = "macos")]
#[test]
fn recent_outside_click_overrides_phantom_blur() {
    let now = 1_800_000_000_500i64;
    // 面板刚打开 500ms（在 3s 幻影窗内），但 50ms 前刚发生过外部点击。
    position::test_set_panel_timers(now - 500, now - 50);
    assert!(is_panel_shown_active());
    assert_eq!(panel_shown_elapsed_ms(now), 500);
    assert_eq!(
        is_phantom_blur(now),
        Some(false),
        "500ms 内的外部鼠标点击绝不能被幻影 blur 吞掉"
    );
    // 清理测试污染的全局原子状态，避免影响同进程其他测试。
    position::test_set_panel_timers(0, 0);
}
