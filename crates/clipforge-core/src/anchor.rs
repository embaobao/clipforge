//! 多屏零遮挡贴边纯函数：主面板右侧 `+gap` 优先，右溢出自动左翻 `-gap`，
//! 垂直顶对齐并夹逼在可见屏幕 `visible_frame` 内；极窄/极矮屏时收缩兜底。

use serde::{Deserialize, Serialize};

/// 屏幕或窗口矩形（单位 pt，原点左上角；字段序列化为 camelCase）。
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Rect {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
}

impl Rect {
    /// 右边缘坐标（x + width）。
    pub fn right(&self) -> f64 {
        self.x + self.width
    }

    /// 下边缘坐标（y + height）。
    pub fn bottom(&self) -> f64 {
        self.y + self.height
    }
}

/// 贴边结果：最终伴随面板矩形与是否发生了左侧翻转。
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CompanionFrame {
    /// 计算后的伴随面板矩形（高度取主面板高度，宽度取 companion_width）。
    pub frame: Rect,
    /// 右侧放不下、自动翻到主面板左侧时为 true。
    pub flipped: bool,
}

/// 计算伴随面板（Companion）贴边位置。
///
/// 规则：
/// 1. 优先放在主面板右侧 `main.right + gap`；
/// 2. 若右侧超出 `visible_frame` 右边界，则翻到左侧 `main.x - gap - width`；
/// 3. 垂直方向与主面板顶对齐，并夹逼不越出 `visible_frame`；
/// 4. 极窄/极矮屏下把宽高收缩到可见区域，位置贴齐可见区域左上角，绝不返回越界矩形。
pub fn compute_companion_frame(
    main_frame: Rect,
    visible_frame: Rect,
    companion_width: f64,
    gap: f64,
) -> CompanionFrame {
    let gap = gap.max(0.0);
    let visible_w = visible_frame.width.max(0.0);
    let visible_h = visible_frame.height.max(0.0);
    let width = companion_width.max(0.0).min(visible_w);
    let height = main_frame.height.max(0.0).min(visible_h);

    let max_x = (visible_frame.right() - width).max(visible_frame.x);
    let right_x = main_frame.right() + gap;
    let fits_right = right_x <= max_x + 1e-6;
    let candidate_x = if fits_right {
        right_x
    } else {
        main_frame.x - gap - width
    };
    let x = candidate_x.clamp(visible_frame.x, max_x);

    let max_y = (visible_frame.bottom() - height).max(visible_frame.y);
    let y = main_frame.y.clamp(visible_frame.y, max_y);

    CompanionFrame {
        frame: Rect {
            x,
            y,
            width,
            height,
        },
        flipped: !fits_right,
    }
}
