//! 多网关配置模型与动作路由：网关只保存 Keychain 账号引用，**结构中没有明文 API Key 字段**。
//! 路由按动作复杂度（简单/复杂）给出主网关与完整降级链顺序。

use std::fmt;

use serde::{Deserialize, Serialize};

/// 网关配置；密钥由 Keychain 托管，`keychain_account` 只是账号键，绝不含明文 Key。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GatewayConfig {
    pub id: String,
    pub name: String,
    pub model: String,
    pub base_url: String,
    #[serde(default)]
    pub is_default: bool,
    /// Keychain 中的账号键（如 `clipforge.gateway.<id>`），不是 API Key 本身。
    pub keychain_account: String,
}

/// 网关配置校验错误。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GatewayError {
    pub code: String,
    pub message: String,
}

impl GatewayError {
    fn new(code: &str, message: &str) -> Self {
        Self { code: code.to_string(), message: message.to_string() }
    }
}

impl fmt::Display for GatewayError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}: {}", self.code, self.message)
    }
}

impl std::error::Error for GatewayError {}

impl GatewayConfig {
    /// 校验配置可用性：id/模型/地址非空，地址为 http(s) 且不内嵌用户名密码
    /// （防止把凭据写进 `base_url` 绕过 Keychain）。
    pub fn validate(&self) -> Result<(), GatewayError> {
        if self.id.trim().is_empty() {
            return Err(GatewayError::new("empty_id", "网关 id 不能为空"));
        }
        if self.model.trim().is_empty() {
            return Err(GatewayError::new("empty_model", "模型名称不能为空"));
        }
        let url = self.base_url.trim();
        if url.is_empty() {
            return Err(GatewayError::new("empty_base_url", "Base URL 不能为空"));
        }
        let rest = url
            .strip_prefix("https://")
            .or_else(|| url.strip_prefix("http://"))
            .ok_or_else(|| GatewayError::new("invalid_base_url", "Base URL 必须以 http(s):// 开头"))?;
        let authority = rest.split('/').next().unwrap_or("");
        if authority.is_empty() || authority.contains('@') {
            return Err(GatewayError::new("invalid_base_url", "Base URL 不能内嵌凭据或缺少主机名"));
        }
        Ok(())
    }

    /// 归一化后的聊天补全地址（委托 stream 模块，不重复实现）。
    pub fn chat_completions_url(&self) -> String {
        crate::stream::normalize_chat_completions_url(Some(&self.base_url))
    }
}

/// 动作复杂度：简单动作优先轻量模型，复杂动作优先强模型。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ActionComplexity {
    Simple,
    Complex,
}

/// 路由结果：主网关 + 降级链（主网关失败时按顺序尝试）。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GatewayRoute {
    pub complexity: ActionComplexity,
    pub primary: Option<GatewayConfig>,
    pub fallbacks: Vec<GatewayConfig>,
}

/// 判断模型名是否属于轻量快速档（mini/nano/flash/haiku/lite/small）。
fn is_lightweight_model(model: &str) -> bool {
    let model = model.to_lowercase();
    ["mini", "nano", "flash", "haiku", "lite", "small"]
        .iter()
        .any(|marker| model.contains(marker))
}

/// 返回校验通过的网关路由顺序（稳定排序，不修改入参）：
/// 1. 默认网关永远排第一；无默认网关时保持输入顺序；
/// 2. 简单动作：默认网关之后优先轻量模型，再是其它模型；
/// 3. 复杂动作：默认网关之后优先非轻量模型，轻量模型降到降级链末尾；
/// 4. 同档内保持调用方传入顺序，无效配置被丢弃。
pub fn route_gateways(gateways: &[GatewayConfig], complexity: ActionComplexity) -> Vec<GatewayConfig> {
    let mut valid: Vec<(usize, &GatewayConfig)> = gateways
        .iter()
        .enumerate()
        .filter(|(_, gateway)| gateway.validate().is_ok())
        .collect();
    match complexity {
        ActionComplexity::Simple => valid.sort_by_key(|(index, gateway)| {
            (!gateway.is_default, !is_lightweight_model(&gateway.model), *index)
        }),
        ActionComplexity::Complex => valid.sort_by_key(|(index, gateway)| {
            (!gateway.is_default, is_lightweight_model(&gateway.model), *index)
        }),
    }
    valid.into_iter().map(|(_, gateway)| gateway.clone()).collect()
}

/// 为一次动作选出主网关与降级链。
pub fn route_for_action(gateways: &[GatewayConfig], complexity: ActionComplexity) -> GatewayRoute {
    let mut chain = route_gateways(gateways, complexity);
    let primary = if chain.is_empty() { None } else { Some(chain.remove(0)) };
    GatewayRoute { complexity, primary, fallbacks: chain }
}

/// 返回默认网关（第一个 `is_default = true` 且配置有效的网关），没有则 None。
pub fn default_gateway(gateways: &[GatewayConfig]) -> Option<GatewayConfig> {
    gateways
        .iter()
        .find(|gateway| gateway.is_default && gateway.validate().is_ok())
        .cloned()
}
