//! `prompt_optimizer` Tauri 命令薄壳（4 个命令）。
//! 复用 `agent::pi::agent_resolve_pi_provider` 解析默认网关与密钥，绝不在前端持久态保留明文 key。

use serde_json::Value;
use tauri::ipc::Channel;

use super::guard::{inspect_prompt, PromptInspectReport};
use super::presets::{list_presets, PromptPreset};
use super::runner::{
    cancel_request, finish_request, next_request_id, register_request, run_optimize_stream,
    OptimizerProvider, PromptOptimizeEvent, PromptOptimizeRequest,
};
use crate::agent::pi::agent_resolve_pi_provider;

/// 返回内置 4+1 优化预设与 4 个原子变换预设清单。
#[tauri::command]
pub(crate) fn prompt_optimize_list_presets() -> Vec<PromptPreset> {
    list_presets()
}

/// 本地零 Token 预检：返回占位符列表、脱敏后的敏感凭据命中与总字符数。
#[tauri::command]
pub(crate) fn prompt_optimize_inspect(content: String) -> PromptInspectReport {
    inspect_prompt(&content)
}

/// 启动一次流式提示词优化，立即返回 `requestId`；事件通过 Tauri `Channel` 增量推送。
#[tauri::command]
pub(crate) fn prompt_optimize_start(
    req: PromptOptimizeRequest,
    on_event: Channel<PromptOptimizeEvent>,
) -> Result<String, String> {
    let resolved = agent_resolve_pi_provider()?;
    let Some(provider_json) = resolved.and_then(|item| serde_json::to_value(item).ok()) else {
        return Err("unconfigured: 未配置可用的模型服务，请先前往设置页配置。".to_string());
    };
    let model_id = provider_json
        .get("modelId")
        .and_then(Value::as_str)
        .filter(|value| !value.trim().is_empty())
        .unwrap_or("gpt-4o-mini")
        .to_string();
    let provider = OptimizerProvider {
        model_id,
        base_url: provider_json.get("baseUrl").and_then(Value::as_str).map(String::from),
        api_key: provider_json.get("apiKey").and_then(Value::as_str).map(String::from),
    };
    let request_id = req
        .request_id
        .clone()
        .filter(|id| !id.trim().is_empty())
        .unwrap_or_else(next_request_id);
    let (seq, token) = register_request(&request_id);
    let spawned_id = request_id.clone();
    tauri::async_runtime::spawn(async move {
        run_optimize_stream(spawned_id.clone(), req, provider, token, |event| {
            let _ = on_event.send(event);
        })
        .await;
        finish_request(&spawned_id, seq);
    });
    Ok(request_id)
}

/// 取消指定在途请求；命中并触发取消返回 true。
#[tauri::command]
pub(crate) fn prompt_optimize_cancel(request_id: String) -> Result<bool, String> {
    Ok(cancel_request(&request_id))
}
