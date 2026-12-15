# Ambient Details：用量与费用显示

> 状态：iOS 已实现，随 PR #216 合并（2026-10-17）；Android 为 PR #138。语音审批不在计划内，`answer_pending` 保持现有行为。

## 时长与 token

- Voice Duration 和 Session Duration 显示为 `HH:MM:SS`，超过 24 小时继续累加。未知时长显示未确认，不显示 `00:00:00`。
- Token 使用 1000 进制的 `K/M/B`，最多两位小数；无障碍标签保留精确整数。
- “普通输入”等于 `input_tokens - cached_read - cache_write`。缓存读取和缓存写入单独显示。

## 费用

| 标签 | 口径 |
| --- | --- |
| 推理参考估算（Luna） | 客户端按标准价目表估算托管推理的 token 费用，包含缓存读写，不含语音和被委派的 OpenCode 工作 |
| 平台会话估算（语音＋推理） | 汇总当前 Live 会话各 `request_id` 的最新平台估算，包含语音和托管推理 |

平台估算已经包含推理部分，两项不能相加，也都不是最终账单。`confirmed` 只表示用量记录的状态。

网关只转发 `estimated_cost_usd`、`request_id`、`confirmed` 和 `status`，客户端无法可靠拆分语音与推理费用，也不能按 `request_id` 前缀猜测。需要分项时，先扩展后端契约。

金额以 USD 显示，保留两位小数；大于零但不足一美分时显示 `<$0.01`。未知和未确认的金额单独标明。

## 布局

指标网格按 Details 的实际宽度使用 1–4 列，不按整块屏幕判断；无障碍大字号使用单列。

实现见 `CarLiveDetailsFormat.swift`、`CarLiveView.swift` 和 `CarLiveProtocol.swift`。
