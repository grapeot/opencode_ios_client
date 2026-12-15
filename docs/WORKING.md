# OpenCode iOS Client — Working Document

> 实现过程中的进度、问题与决策记录

## 当前状态

### 批量归档性能（2026-12-14，分支 `fix/bulk-archive-performance`）

起因：iPhone 上一次归档 829 个 session（30 个根，其余是 sub-agent）时明显卡顿。旧实现逐个串行 `children` + `PATCH`，每成功一个就改写一次 `sessions`。

- [x] 按层归档，同层最多 4 个并发，子先于父；原有的 404 复核、未加载子会话拦截、失败时保留父节点均保留。
- [x] 批量归档期间，PATCH 结果与 `session.updated` 先进缓冲，每 300 ms 合并写一次列表。打开、发送、刷新 session 前先落盘缓冲；换 host 丢弃，换项目只更新已显示的行。
- [x] `SessionStore.currentSession` 单独存储，聊天页不再因其它行变化而重算消息分组。
- [x] 归档栏显示已处理数与总数。
- [ ] 其它客户端发起的大批量归档不走缓冲，SSE 仍逐条更新。

### Session 列表找回恢复过的会话（2026-11-27，分支 `fix/session-list-restored-sessions`，PR #233/#234 后续）

起因（Android PR #146 独立 review 发现，两端共有）：恢复归档写 `archived = -1`，server 原样存入 `time_archived`（PATCH 只接受数字，projector `.set(sessionRow)` 跳过 undefined 字段，没有清空的写法），而 `/experimental/session` 的未归档过滤是 `time_archived IS NULL`；客户端 `isArchived` 只认 `> 0`。结果恢复过的会话（含历史上恢复的）在过滤路径下活跃区、归档区都看不到，只有当前选中的还在。

- [x] `Session.isRestored`（`archived` 非空且 ≤ 0）。
- [x] 完整加载（新目录、下拉刷新）额外用 `archived=true&roots=true` 分页扫该目录全部根（每页 300、最多 10 页），恢复过的根放进活跃区；子会话展开时懒加载（`mayHaveUnloadedChildren` 覆盖恢复行）；已展开的恢复行在扫描后补拉子节点。依据：恢复总从子树顶端开始，根只占全部行的一小部分（live 实测最近 1200 行里 1143 行是子会话）。
- [x] 增量刷新不重扫，保留本地恢复行，不把它们当成首页范围内消失的行，也不重复算进深页；扫描失败只记日志，不影响活跃列表。归档区分页遇到的恢复行也加入活跃列表。
- [ ] 已知限制：活跃父会话下单独归档又恢复的子会话不是根，扫不到；本设备恢复的会留在列表里，别处恢复的要等打开归档区翻到它。
- [x] 验证：`SessionListArchiveFilterTests` 新增 3 项（扫描进活跃区与增量保留与下拉重扫、恢复行子节点不重复、扫描页数上限），MockAPIClient 把扫描请求记到单独的 `restoredScanRequests`。

### Session 列表活跃分页与老 server 探测（2026-11-27，分支 `fix/session-list-active-paging`，PR #233 后续）

PR #233 把活跃列表一次拉全（上限 3000），只适合归档占绝大多数的 server。活跃会话多的用户每次切 session 都要重拉全部活跃行（2000 行约 1.6MB），超过 3000 的会被静默截断且无法再翻到；作者本机另一个项目就有 2233 个未归档会话。

- [x] 活跃列表首屏只拉最新 400 条；load more 用游标增量拉下一页，不重复下载前面的页；去掉 3000 上限。
- [x] 切 session 等触发的刷新只重拉第一页并合并：第一页最后一行之前的范围由新结果为准（范围内消失的行即被归档或删除，移除），更早的深页保留原样，状态可能滞后；load more 过的深页游标保留。下拉刷新整体重置分页。
- [x] 老 server 探测：health 版本明确低于 1.2.11 时不探测 `/experimental/session`；尚未确认支持的 host 探测出任何错误，先用旧窗口加载本次、不记结论。依据：1.2.0–1.2.10 把未知路径转发到 app.opencode.ai，实测返回 HTML 200（客户端解码失败后正常回退），只有连不上外网的老 server 会得到 5xx 或超时。
- [x] 独立 review 后修正：分页、归档区、懒加载按"当前列表是否来自过滤路径"（`usesFilteredSessionList`）判断，不按 host 标志；legacy 窗口 apply 时清掉过滤路径的分页状态（"/" 启动的 server 默认目录走旧窗口、选定项目仍过滤时，原来会把旧窗口行当深页或把 load more 打到别的目录）。静默回退只对版本不可判定的 host（nil、"local"、"0.0.0-…"），已知版本的错误照常报出；任务取消不回退。边界改用服务端 `nextCursor`，保留深游标时取较小值。
- [ ] 已知限制（未改，待定）：活跃父会话在第一页、其子会话在更深的页时，展开父会话只看到已加载的子会话，load more 翻到前看不到；父会话在深页时子会话暂作孤儿根显示。可选修法是活跃行展开时也懒加载 `/children`。
- [x] 验证：`SessionListArchiveFilterTests` 32 项；全量 1055 项 / 107 suites 通过（exit 0、xcresult Passed；其中一次全量 `CarLiveControllerTests.emptyHistoryStartClearsPreviousConversation` 等待超时，单独重跑 3 次均通过，重跑全量通过）。两轮独立 review，must-fix 与 should-fix 均已处理。Xcode 27.1 签名构建已原位装到 iPad。
- [ ] 按用户要求不合并，等验收。

### Session 列表只拉活跃会话（2026-11-27，分支 `fix/session-list-active-only`）

起因：批量归档一千多个含 sub-agent 的 session 后整个 app 卡顿。V1 `GET /session?limit=N` 不过滤归档，按 `time_updated` 倒序，归档又不刷新这个时间；实测 live 最近 1200 行里 1130 行已归档、1143 行是子会话，只有 9 个活跃 root。客户端把整窗留在内存，每次重绘对全量做 indicator 与 tree 派生，`ChatTabView` 还因读整张 indicator 表随任何 session/status 变化整页重绘。为选中这一千多行必须点两次 load more，窗口停在 1200 直到切 host。

- [x] 活跃列表改走 `GET /experimental/session`：服务端默认排除归档，跟随 `x-next-cursor` 拉全（游标须严格递减，上限 3000）。该接口不带 directory 时返回所有项目、带 directory 时精确匹配 `session.directory`，所以总是显式传目录：选定项目用它，否则用 `GET /path` 的 instance 目录，退而用 `/project/current` 的 worktree，结果为 `/` 时走旧路径；解析结果按 host 缓存。取舍：同项目其它目录的 session 不再出现在默认列表。
- [x] 不支持该接口的 host（404/405/501、HTML 200 解码失败、unsupportedURL）按 host 记住并回退原 `/session` 窗口，行为不变；其它错误照常抛出，不降级；已确认支持的 host 目录解析失败时报错而不混入旧窗口。
- [x] 归档区展开时按页拉"归档子树顶端"（`archived=true`，客户端保留已归档且父节点不是已知已归档的行，含活跃父节点下单独归档的子会话），一次加载最多读 4 个 300 行服务端页直到攒够 50 个；归档行展开时懒加载 `/children`。restore 无视展开缓存逐层并发拉齐后代，任一层失败即报错且不做 PATCH；发送路径的自动恢复只恢复已加载子树。
- [x] 只有分页或展开加载进来的归档行在刷新时保留；本设备归档后若归档区已加载，重载第一页；切项目目录重置归档分页，归档加载按目录区分进行中状态；跨目录的慢返回不覆盖新目录；404 的当前行不随保留集回来；重载后已展开的归档行补拉子节点。
- [x] `SessionListView` 与 iPad 侧栏每次 body 只算一次 tree，归档 tree 只在可见时算；`ChatTabView` 把读 indicator 表和后代扫描的部分拆进 `ComposerSessionIndicatorRows` 子 View。
- [x] 独立 code review 一轮（1 must-fix + 9 should-fix 均已处理）；新增 `SessionListArchiveFilterTests` 17 项。
- [ ] 未改：批量归档仍逐个串行 `children` + `PATCH`、每成功一个 upsert 一次；`ChatTabView` 的消息分组仍经 `currentSession` 读整个 `sessions` 数组。活跃集变小后代价随之下降，留作后续。
- [ ] DSH shim 目前没有 `/experimental/session` 和 `/children`，走回退路径；shim 侧另开 PR 补齐。

### Watch Ambient（Experimental，PR #223）

- [x] Antigravity 起草 PRD/RFC，完成异步设计与实现审查；新增 watchOS 11 App、独立手机桥接 client、工具去重和结果分片、gateway 确认后回执。
- [x] 修复审查项：commentary 按入队顺序提供、8 秒未确认后丢弃且不记成功；确认重试遍历快照；手机初始化重连 20 秒截止；保留手机自身后台音频 hold 分支。
- [x] 真机语音收播、工具回传与一次手机后台初连已成功；显式重连也能恢复。手机前台近场或后台下，回答中或第二轮仍可断开，后续重连不能消除复发。按用户要求作为 Experimental 集成。
- [x] 关闭共享 15 秒单调时钟预算；硬件清理保留所有权至完成，阻止新采集重叠。Watch 发送截止 5 秒，不自动重连、不重放工具；精确 owner 替换旧租约，旧 end/poll 不清新 run。修复 probe 遗留 busy/run，复用 iOS 图标。
- [x] 最终 socket 诊断增量后，全量 1011 项测试 / 106 suites 通过（exit 0、xcresult Passed）；另有 11 项后台返回与 11 项传输测试定向通过，iPhone+Watch 签名构建及 visionOS Simulator 构建通过。关闭与重连独立审阅无 P0/P1。
- [ ] 多轮语音稳定性未解决：已知直接触发点是音频帧发送未完成后客户端 5 秒退出，底层原因未确认。手机日志仍有工具结果与桥接正常回包，不能据此归因于 WatchConnectivity。持续后台、锁屏和 SSH 唤醒恢复未验收。
- [ ] 新增 socket/场景/帧数聚合诊断不含音频、正文、URL、凭据或错误描述。最新原生日志在手表上可列出，但开发文件传输通道断开，尚未读回；手表已常亮解锁并邻近手机，不再把导出失败归因于摆放或锁屏。构建、测试与安装不代表持续语音验收。

本轮开发证据保存在 ignored `.occlient/watch-ambient/`，保留原有权限 metadata 迁移与其他未提交工作。

### 当前轮：Ambient 后台 / 耳机 / 息屏语音（PR #216 已发布，未合并）

PR #215 的最终 48pt UI 增量 review 为 PASS，无 blocker；按用户授权已合并，merge commit `f3b6485`。本轮分支 `feat/ambient-background-voice` 从合并后的 master 创建。2026-10-17 已按用户授权原位部署后台版本，随后部署共享音频会话清理修复；后台实际收音与播放效果仍待用户复测，不能以安装成功代替真机行为验收。

- [x] 复核 Apple playAndRecord / record 后台 audio 要求及 route-disconnect / interruption 行为；参考独立 App 的后台实现。
- [x] 正式客户端适配：延续用户已开启且已启动采集的通话，保留必要 SSE/SSH；未通话时正常后台断开，后台结束后回收连接。
- [x] 保留系统中断、耳机/USB/AirPlay/CarAudio 外部路由断开、显式结束、host/project/功能开关失效后的清理，不自动重开麦克风；更新现有麦克风用途说明。
- [x] 独立 Cursor code/privacy 审查文件均已读回，结论 PASS。修复低项：await 前捕获 background epoch，晚到网络清理必须仍属于同一 epoch，不能断开替换连接。
- [x] 最终 940 项单测（99 suites）正常通过；5 项 Ambient UI 在最后 epoch-only 修正前通过，签名 iPhone 构建已在修正后重查成功，产物 UIBackgroundModes 只有 audio。没有真机/耳机/息屏实测。
- [x] 后台语音提交 `b2f79e6` 已发布为 [PR #216](https://github.com/grapeot/opencode_ios_client/pull/216)，保持未合并；初次发布时未部署，2026-10-17 后续部署记录见下。
- [x] 2026-10-17 修复空闲或仅在转写的 Chat 清理误调用麦克风 discard，以及空闲旧 TTS 清理误释放共享音频会话。新增回归覆盖真实清理辅助入口与所有权判断；未执行真实 SwiftUI scenePhase 或 AVAudioSession 设备断言，不宣称已证明用户报告的唯一原因。修复版已原位安装并启动。
- [x] 按用户要求，由 Antigravity 整体重写为“项目经理 + 语音助理”的精简 prompt：定位会话后先读历史，按上下文派发；进度询问只查询；明确原文转发时保留原文；当前入口、用户及另一个会话的称呼分开，本地纠正不自动转告。继续工具不提供模型参数，异常模型依据实际可见元数据核查；已受理不等于完成，也不承诺未实现的主动通知。iPhone 前端 169、后端 1325 个 Unicode 字符；与 Android 共用核心，仅替换平台名。八工具及 required 参数未改。
- [x] 新 prompt 与音频清理修复合并验证：945 项单测 / 99 suites 正常通过，签名 iPhone 构建通过。三类交互场景已做文案审核；未做付费模型行为评测。部署、测试及 prompt 对齐证据仅保存在 ignored 工件目录。
- [ ] 新 PR 保持未合并，等待用户测试及后续指示。手机 WDA 自动化保持关闭。

调研依据与范围记录在 ignored 的 `.occlient/live-integration/background-voice-next-plan.md`、`background-voice-apple-evidence.md`，实现交接及未验收边界后续追加。

前一 checkpoint 记录：原实现 owner 停止后保留研究与源码；Cursor 大范围接管任务 900 秒超时、无最终 JSON，未据此认定无修改或已完成。随后用预创建 chat、stream-json 和先写 checkpoint 的小任务修复跨文件 private 访问，exit 0、最终 success/is_error=false、session 匹配。当时主线程本地 939 项单测（99 suites）、5 项 Ambient UI 均正常通过，真机签名构建成功并核对产物 `UIBackgroundModes=[audio]`，审查仍在独立进行。未部署新后台版、未开启手机自动化，不把这些本地结果当作耳机/息屏实测。

最终验收补记：epoch 最小修复调用仍超时，但源码及 completed checkpoint 已落盘，主线程读回并通过 940 项实际测试后接纳源码，不把 CLI 退出 124 改成成功。最后 code-review 续接已写完 PASS 文件和 PR 稿，CLI 收尾报 WritableIterable closed/exit1；调用保留失败，审查产物与相应源码/回归证据由主线程再次核对。privacy 续接 exit0、同 session、两项 nit 关闭。发布证据：`background-voice-epoch-unit.log`、`background-voice-ui.log`、`background-voice-publish-device-build.log`、`cursor-background-code-review.md`、`cursor-background-privacy-review.md`，均在 ignored `.occlient/live-integration/`。仍不部署手机、不启动 WDA，新 PR 不 merge。

### PR #215 追加 UI：麦克风胶囊输入电平（48pt 已部署）

- [x] 保持三按钮布局，48pt 麦克风 capsule 内部按真实 inputLevel 自底向上填充，外轮廓、支架、底座固定；上升 65ms、回落 320ms。另两个图标仍 28pt，按钮高仍 72pt。
- [x] Ambient Mode Tab 将 car.fill 改为静态 waveform，沿用现有选中样式；内部标识和设置键不变。
- [x] 静音保留斜杠与选中底色，填充立即清空；未连接、连接中或正在结束时停用；详情保留原始 RMS 精确数值。UI 使用 sqrt(raw / 0.25) 映射，不改写真实输入值。
- [x] 电平初版全量 917 项单测（97 suites）与 5 项 Ambient UI 通过；40pt 定向 10 项电平单测和图标 UI 通过；最终 48pt 再跑 10 项电平单测及真机签名构建通过。低/中/高/静音及深色合成截图已读回，40pt 截图无裁切；48pt 尺寸变更后不重复无关全量测试。
- [x] 用户授权 review 在后台继续、不等待其完成即可部署。48pt 正式客户端已原位安装并正常启动 Ether，证据 `microphone-meter-install.json` / `microphone-meter-launch.json` 均为 success。WDA 保持关闭，不自动开麦、不 merge。

证据在 `.occlient/live-integration/`：`microphone-meter-unit.log`、`microphone-meter-ui.log`、`microphone-meter-48-unit.log`、`microphone-meter-48-device-build.log` 和 `microphone-meter-visual/`。截图仅为合成数据，不代表手机实际收音验收。代码与验证说明待同步更新到现有 PR #215。

### PR #215 追加修复：后台返回时崩溃 / Ending Voice 收尾（已部署）

- [x] 两份最新设备 crash 均为音频队列 SIGABRT，指向 clearPlayback 后对停止的引擎调用 player.play；原始设备工件仅保存在 ignored 目录，不提交。
- [x] clear 入队捕获 capture/playback 代际，只清缓冲并 stop，不再重启 player；仅有 PCM、引擎运行且同代的 schedule 路径才 play，过代清理不碰新 player。
- [x] 关闭预算起点在任何 await 之前，采用 ContinuousClock；发送 close 与关闭 socket 均受剩余预算约束，不 join 挂起的发送；重复 stop 共用任务，取消不忙等，保留正常 usage grace，不 abort OpenCode。
- [x] 用户授权的本地 metadata 日志位于 Application Support 的 CarLiveLifecycle/events.jsonl，固定字段/字符串白名单，无正文、音频、凭据、URL；utility 队列写入，正常 I/O 下按 128KiB 目标裁剪，不宣称待写队列或失败场景下有硬上限。
- [x] 本地 907 项单测（96 suites）与真机签名构建通过；增量 code/privacy review 均 PASS。本轮未重复未改动的 UI suite，不将单测等同真机复现。
- [x] 修复提交 `a404059` 已更新到 PR #215，并原位安装、正常启动 Ether；`background-return-install.json` / `background-return-launch.json` 均为 success。不恢复 WDA 控制，不 merge；修复版最小化/恢复效果待用户手动验收。

现有证据与记录位于 `.occlient/live-integration/`：`background-return/metadata.md`、`background-return-unit-3.log`、`background-return-device-build.log`、`background-return-code-review.md`、`background-return-privacy-review.md`。WDA 已关闭会话并 shutdown，owned runner 退出，服务不再可达；仅本地开发继续。真实最小化/恢复效果仍待用户在修复版上验证。

### PR #215 追加修复：前台跨页面保持语音（已更新并部署）

- [x] App 内切换 Chat / Files / Settings 等页面不结束 Ambient Live；返回时沿用同一会话和字幕。
- [x] 移除右上角重置语音会话入口和左上角逐句模式菜单，正式入口只保留 Live Voice；旧模式偏好不再影响路由，删除 LegacyCarModeView。
- [x] 连接任务归 AppState 持有，以 UUID + epoch 保护旧连接尾部不取消新任务；显式结束、后台、host/project 切换与关闭功能时仍清理，HTTP token 先退役。
- [x] 全量 893 项单测（95 suites）、Ambient UI 5 项、入口/兼容 UI 5 项通过，另 1 项 iPad 专属跳过；所有 runner 与结果包正常验收。增量 code/privacy review 均 PASS，真机签名构建成功。
- [x] 修复提交 `a5c63de` 已更新到 PR #215，正式客户端原位安装并正常启动 Ether；`foreground-install.json`、`foreground-launch.json` 均为 success。PR 保持未合并，等待用户测试确认。

证据位于 `.occlient/live-integration/`：`foreground-unit-3.log`、`foreground-live-ui.log`、`foreground-entry-ui.log`、`foreground-device-build.log`，以及 `foreground-code-review.md` / `foreground-privacy-review.md`。早先全量悬停定位为测试 token 污染共享 Keychain；Builder token 访问现走注入凭据接口，`.noExternal` 不读写真实 Keychain，正常设备默认 Keychain 存储键不变。合成截图 `foreground-ui-ready.png` 已读回；其右上加号仅为 fixture 结果更新控件，不是生产入口的新会话按钮。

范围仍为前台语音；本轮没有授权加入后台或息屏持续录音。

### Ambient Mode 本轮收尾（已发布 PR，等待用户真机验收）

- [x] Ambient Mode 可见命名、同排大图标、Mute 明确选中状态、瞬时 Stop Playback、红色 End Voice；保留本地化读屏标签。
- [x] 播放音量条复用系统 MPVolumeView，不新增音频放大链路。模拟器只验证真实容器布局，不冒充硬件音量可调。
- [x] 检查既有日志并改进交错字幕与播放打断：未取得历史语音事件日志；字幕按角色独立聚合，音频时间间隔大于 2 秒才分段，缺时间戳或投递延迟不切碎；本地播放抑制仍待真人听感验收。
- [x] 八工具包含 archive_job / unarchive_job：发现服务端子树，归档子孙先、根后，恢复根先、子孙后；取消归档写 0，逐项回读，部分失败不报全树成功，不 abort 或重建任务。
- [x] 独立 subagent code review 和 privacy review 最终均 PASS；修复 token 复用、HTTP 退役延迟、TLS 降级和折叠读屏正文等 finding。
- [x] 最终 886 项单测（94 suites）、4 项 Ambient UI 正常通过，wrapper / xcodebuild / 结果包均验收；真机签名构建成功，合成界面截图已读回。普通编译与测试问题已修复并保留失败记录。
- [x] 正式客户端已原位安装并正常启动 Ether；安装、启动记录均为 success，未自动打开麦克风或发起付费语音。

用户最新确认按 as-is 收尾：不加入正式客户端后台或息屏持续通话；仅后台停止，临时 inactive 保持。允许提交并发布新 PR、部署 Ether；不 merge，等待用户真机测试及明确确认。

首次实际查询确认当前分支没有 PR，已先告知用户；用户随后明确授权 publish 新 PR。功能提交 `f79df5d` 已发布为 [PR #215](https://github.com/grapeot/opencode_ios_client/pull/215)，状态 OPEN、未合并，GitHub 报告 MERGEABLE / CLEAN。等待用户真机测试和明确确认。

最终证据：`.occlient/live-integration/ambient-release-unit.log`、`ambient-release-ui-2.log`、`ambient-release-device-build.log`；审查记录为 `final-code-review.md`、`final-privacy-review.md`，均在同一 ignored 目录。图标截图为 `ambient-release-ui.png`。非阻断后续项：部分子节点写入失败时，partial 中的根 archived 元数据仍可能沿用发现快照；返回 ok=false，不会报告全树归档成功。工具实际语音与系统音量滑块由用户真机验收。

- **最后更新**：2026-10-16
- **基线**：`4a9b11e`；本轮分支 `feat/car-mode-hosted-live`。
- **编译/测试**：最终 886 项单测、94 suites 和 4 项 Ambient UI 正常通过；code/privacy review 均 PASS；真机签名构建成功。初轮 856 项及旧模式 UI 记录保留如下。
- **Phase**：本轮 as-is 版本已发布 PR #215 并原位部署；证据 `.occlient/live-integration/ambient-release-install.json`、`ambient-release-launch.json` 均为 success。保持未合并，等待用户确认。

### 2026-10-16 — Hosted Live Car Mode 初轮接入记录

| 项目 | 当前记录 |
|---|---|
| 平台合同 | AI Builder Space PR #65 已合并；本地 master `5ce8b64`，以 `docs/speech_live_websocket.md` 为准 |
| 认证 | 复用现有 Builder token；OpenCode host 凭据留在手机；不引入 OpenAI key |
| 客户端范围 | 唯一 shipped app tree 内新增 Live controller / transport / audio 与工具桥；现有 Car Tab 接入 |
| 工具范围 | query_jobs、get_session_messages、start_job、continue_job、stop_job、answer_pending |
| 兼容边界 | 保留显式旧逐句模式及导航、Health 权限和回调链；Live 失败不自动切换或重放 |
| 生命周期 | 切 host/project、后台与新对话作废旧语音所有权；关闭语音不 abort 后台任务 |
| 界面 | 双向字幕、对话内工具参数/结果、自动滚底、折叠连接与费用详情 |
| 本轮验证 | 最终单测 856 / 94 suites 正常通过，证据 `.occlient/live-integration/full-unit-release-2.log`；Live UI 3 项 Passed，旧 Car UI 4 项 Passed、1 项跳过，两个 UI runner 均正常退出 |
| 仓库边界 | 保留已有 README 修改与未跟踪工件；本轮未提交、推送；已按授权原位安装 Ether |

静态读回与独立审查后修复：旧工具结果跨代写入、旧 start 停止新采集、服务端主动关闭未停采集、音频发送失败静默忽略、发送队列 actor 重入、播放片段过早 idle、配置变化沿用旧音频格式、长历史超过函数结果 64KiB、transport retire 误关新代。字幕和工具使用同一递增 sequence，工具穿插后同角色字幕另开行。平台门户费用按 request_id 替换，与本地 token 估算分列。

先前 851 项运行出现传输请求 bodyStream 测试错误及超时，不计为通过；修复后曾正常通过 851 项，最终时间线版再通过 853 项。UI 首轮在 AX 初始化超时，未执行用例；重启本 repo 模拟器后第二轮执行三项，滚底用例通过，两项失败保留于 `.occlient/live-integration/live-ui-2.log`，不记为 UI 通过。独立原型的后台语音与新对话改动在其自己的仓库验证、提交并安装，不混作正式客户端设备验证。

最终 UI：工具行与详情按钮由约 20pt 改为至少 44pt，费用详情限制高度并可滚动。三项 Live UI 全部通过，证据 `.occlient/live-integration/live-ui-3.log`；旧模式、开关、Health 本地权限 sheet、旧结构化回复 UI 回归通过，证据 `.occlient/live-integration/legacy-ui.log`。合成 fixture 截图 `.occlient/live-integration/final-live-fixture.png` 已读回，控件无遮挡，无用户数据；不代表真实语音双工验证。新开始的空历史同时清字幕和工具行，权限拒绝或缺 token 保留旧画面；相关新测试使最终单测增至 856 项。

Ether 部署：`.occlient/live-integration/device-build.log` 为 BUILD SUCCEEDED。首次及一次有界重试的安装都返回 CoreDevice 4016，`installedApplications` 为 0；未启动 app。设备列表显示 connected 不等于可以取得 power assertion / trusted remote service。证据为 `device-install.json`、`device-install-retry.json` 和 `device-apps.json`，均在同一 ignored 工件目录。需用户解锁并恢复设备连接后继续安装，不能宣称正式客户端已部署。

部署后续：用户说明此前正在系统更新，重启完成后再次授权安装。`device-install-after-update.json` 返回 success，installedApplications 为 1。启动命令等待 30 秒超时，随后 `device-processes-after-update.json` 查询成功，确认 OpenCodeClient 进程正在运行。由此确认已原位安装且 app 已运行，不把启动命令的超时记录改写为正常退出。尚未自动启动麦克风或调用付费 Live，真实语音体验待用户验收。

### 2026-10-16 — 预览关闭与来源校验收尾

追加三栏导航简化：删除 Sessions 齿轮旁重复布局入口，三栏只保留聊天模型按钮左侧入口，隐藏最右聊天栏的系统 Chat / Files / Settings；Focus、窄窗口与 iPhone 恢复系统导航，聊天仍为原 TabView 子实例。布局选择改为同图标按钮加 confirmationDialog。最终 807 项单测、iPad 导航 UI 3 项（另 1 项 phone-only 跳过）及 iPhone UI 1 项正常通过，主线程已核对结果包和 Regular / Focus 截图。最终导航代码通过 visionOS Simulator 编译；前一版预览代码的 visionOS archive 成功，不混作最终导航 archive。新一轮合并范围 code/privacy review 在后台进行；按最新授权提交 PR 并部署两台设备，等待用户验收后再合并。

PR #213 合并后的 follow-up：sheet dismiss 在 `Task.yield` 后仅清捕获序号，不擦新 pending 请求；布局测试按钮仅限 `DEBUG`；Files 导航栈已空时不设 `ignoreNextShrink`，避免吞掉下一次返回。外部文件链接以 `ExternalFileOpenOwner` 保存已加载文档的 host 快照与 chat-bound session（Files 为 nil），于 stage / adopt / layout 校验。同文件从 Files 转为 Chat 时仅重绑 session，不重拉正文。WK 按文档 identity 重建，晚到回调仍校验原 owner；pending 事件按序号观察，使同 path 不同 workspace 不漏。

最终验证：807 项单测（89 suites）、PreviewMigration UI 2 项、同文件来源重绑定 UI 1 项均正常 exit 0，结果包为 Passed；Xcode 27.1 generic visionOS Release unsigned archive 成功。重绑定回归保持正文加载次数 1，并通过已渲染页面 bridge 和生产 handler 断言链接 pending owner 为 session-b，不声称验证了网页链接的真实点按。此前失败源于 fixture 当前 session 未匹配及 probe 重置，失败记录保留。独立 code/privacy review 无剩余 must-fix。用户随后要求追加三栏导航简化，完成后提交 PR 并原位部署 iPad 与 iPhone，保持未合并，等待用户验收。

### 2026-10-16 — visionOS 归档输入辅助栏兼容修复

修复 build 135 中 `ChatComposerTextView` 调用 visionOS 不可用的 `leadingBarButtonGroups` / `trailingBarButtonGroups` 导致的六处编译错误。辅助栏的状态、保存、清空与还原限制在 `#if os(iOS)` 内，其他平台使用空实现；保留跨平台 `inputView`、焦点与中文输入处理，iOS 执行顺序不变。

Xcode 27.1 本地 visionOS Release 无签名归档成功，产物为 `xros` / `xros27.0`、设备族 `[7]`；iOS `EffectiveLayoutTests` 22 项通过，wrapper 和结果包均正常通过。本地结果验证编译与归档，不代表云端签名或上传已成功。

### 2026-10-16 — 粘贴外观与无键盘光标反馈

按反馈将粘贴键改为蓝色图标，去除大实底框：原生 `UIPasteControl` 保留 44pt 点击区，底色融入语音栏，浅、深色均已截图核对。系统 `configuration` 仅可在构建时配置，主题变化只重建粘贴控件，不修改返回的不可变配置。

语音优先文本支持点按定位光标且不弹软键盘，仅显式键盘按钮才唤起系统键盘；有焦点时粘贴按选区插入，未聚焦时末尾追加。只在输入模式真正变化时刷新输入视图，session / host 切换用 `focusResetEpoch` 释放焦点，避免光标与粘贴状态不一致。独立 code / privacy review 的问题已修复闭合。

验证：794 项单测（89 组）、iPhone UI 六项通过（一项 iPad 专属跳过），iPad 新增光标与粘贴单项通过，均正常退出并取得通过结果包。UIKit 设置选区偏移 1 验证 `a+sentinel+b`；UI 测试按实际选区匹配，不把它描述成点按文字中间的证明。已原位安装并启动两台配对真机，PR #211 保持未合并。

### 2026-10-16 — 专注布局与语音优先输入

实现设备本地自动 / 专注布局，默认自动；大屏专注模式沿用单内容聊天与文件预览并保留输入区，同轮 `GeometryReader` 测量三栏且保持同一聊天实例。语音优先默认关闭，开启后草稿可选文字但不自动弹键盘，提供显式键盘与原生 `UIPasteControl` 纯文本粘贴；粘贴和键盘与麦克风共用语音栏，缩短波形并节省一行，麦克风和发送位置不变。异步写入按来源 host / session 归属，发送失败合并原文、新增文本及按 ID 去重的附件。独立 code / privacy review 的实际问题已修复并复核。设计见 [focus_voice_input/design.md](features/focus_voice_input/design.md)。

最终源码在 Xcode 27.0 / iOS 18.4 下通过 89 组 790 项单测，iPhone 16 UI 五项通过、一项 iPad 专属跳过；两个 wrapper、xcodebuild 和结果包均正常通过。Xcode 27.1 / iOS 18.4 下 iPad mini 专注预览自动→专注→自动及竖→横→竖单项通过，runner 正常退出，三张截图已读回。Duo 27.1 上草稿点击与实际系统粘贴的单项测试也取得正常退出的通过结果。

Xcode 27.1 部分整组运行在结果收集阶段超时，失败证据保留，不计为通过。Duo 内屏开合尚未验证，`XCUIDevice` 旋转未改变 Duo 窗口，不声称全面就绪。已完成配对 iPhone 的签名构建与原位安装、启动；麦克风、跨应用粘贴及握持体验仍由用户真机验收。PR 保持未合并。

### 2026-10-14 — 父行蓝色提醒按来源版本确认

P 的子 C/D 未读时，打开 P 再切走不再重复显示同一批蓝色提醒；C/D 内容仍保持未读。实现涉及 `AppState.swift`、`AppState+Sessions.swift`、`Stores/SessionReadStateStore.swift`：每行保存正数 updated 的逐来源确认，仅在 `selectSession` 开始时该行确实显示蓝且状态可信才同步捕获、提交快照。确认只影响该行，不停止向更高祖先传播；C=100、D=200 确认后 C=101 仍重新提醒。current 期间的新后代版本不在退出时确认。

`lastViewedAt`/`failedAt` 与来源未读谓词保留；不把打开父理解为读过子。可选字典兼容旧 JSON，按设备本地 host profile 隔离，分页移出不清理，确定删除清理行及来源引用。本轮只修复汇总提醒，仍继承来源 `updated > lastViewedAt` 的时钟局限及相同 updated 无法区分内容变化的局限；未实现 self 版本迁移、消息 revision 或服务端协议变更。有效合同见 [设计](features/session_row_indicator/design.md#内容已读与父行提醒确认)。

两个测试文件为 `SessionIndicatorTests.swift` 与 `SessionReadStateStoreTests.swift`。定向通过 43 项，证据 `.occlient/test-runs/unit-20261014T045654Z-MrJ8zA/`；随后一次全量通过 763 项、87 suites，证据 `.occlient/test-runs/unit-20261014T045728Z-IuLjlH/`。两个 runner 与 xcodebuild 均 exit 0，xcresult parsed/Passed。覆盖原问题、子未读、祖先独立、来源已读清除祖先贡献、兄弟乱序新 token、补载及分页、父自身更新、current 期间更新退出不吞、非蓝状态、旧 JSON、host 隔离和删除引用。

主线程独立复跑43项定向测试，xcodebuild、wrapper与结果包验收均为0；证据 `.occlient/test-runs/unit-20261014T045918Z-6I7UDt/`。独立code/privacy审查无HIGH/MEDIUM阻断，设备构建通过（`.occlient/parent-unread-device-build.log`）。本轮未运行UI runner，Android未改；按用户授权先合并再部署iPad。此前runner工作保留如下。

### 2026-10-14 — 测试 runner 实时日志与失败闭合验收

将独立 review 后的 P1 稿落入两个 runner 及 `lib_test_observability.sh`。原 `lib_simulator.sh` 字节不变，app 源码和 XCTest 用例不改。保留已有 UUID/DerivedData/ONLY/REBUILD/launch skip 规则，移除日志过滤，增加完整实时 tee、阶段时间、原始码与最终验收分离、每轮独立日志及显式结果包。新增参数及 exit 0/65/73/74 边界详见 [tests.md](tests.md#日常-runner日志结果证据与退出码)。完整 stdout 仅用于本地开发；ignored 不保护公开控制台。

`scripts/tests/test_runner_observability.sh` 从 repo 独立运行，无 workspace 私有路径；35 个 mock 场景及 8 个临时 repo 的真实 Git 边界场景均通过，覆盖原码保留、两入口结果证据失败闭合、实时日志、超时/中断及输出根保护。最终回归证据为系统临时目录 `occlient-runner-tests-MEDWvp`，不入库。

真实验收只运行一次 `OPENCODE_TEST_ONLY=OpenCodeClientTests/SessionIndicatorTests`，显式指定已释放的 iPhone 16 / iOS 18.4 UUID，复用 `.occlient/DerivedData`，固定 Xcode 27.0 / 27A266a，阶段期限 180 秒。preflight 1 秒、build 19 秒、test 9 秒、xcresult 查询 0 秒，总计 29 秒；各阶段 command/tee/wrapper 均 0，36/36 单测通过。首次最终 acceptance 为 65：真实摘要字段是 `result`，而隔离 mock 先前假设 `testResult`。仅修正 parser 字段并抽出可离线验证的解析函数，新增去除设备身份、时间和路径的真实摘要子集 fixture，随后重跑离线 43/43。

原始运行证据 `.occlient/test-runs/unit-20261014T045115Z-upLXrl/`（含完整 `invocation.txt`、日志、原始 state 和 xcresult）保持首次状态，不改写为成功。使用该 JSON 的新 parser 回放保存在 `.occlient/test-runs/schema-replay-eNXcbT/acceptance.tsv`：parsed / Passed、verification passed、acceptance 0。这是保留证据的离线验收，不是第二次真实 runner 执行。未运行 UI、全量测试、设备部署或附件 A/B；未操作 live server。

主线程随后使用修正后的脚本独立运行同一36项suite，所有阶段及最终验收均为0；preflight/build/test/result耗时分别1/10/8/1秒，总20秒。真实证据在 `.occlient/test-runs/unit-20261014T045436Z-lZEijV/`，与首次失败记录分开保存。独立code/privacy复核通过，无剩余阻断；该验证没有改变UI附件策略。

### 2026-10-14 — iOS composer 恢复有用活动说明

用户实际使用发现 composer 在其他信息为空时只剩绿灯，缺少可读解释。仅在 iOS composer 恢复当前活动文字：可信自身执行优先复用 running turn / activity tracker 文本；缺失时显示“处理中 / Agent working”。仅后代在执行时显示“子代理正在运行”，不显示数量。待处理、失败、重试与待同步保留明确说明，语音状态合并并去除相同片段；文本已有语义时不重复朗读装饰灯。

presentation 增加可信 `ownIsActive`，防止因后代绿灯或过期 raw busy 而冒用自身旧活动。列表仍是灯＋分支图标数字，不恢复冗余 Execution active / N descendants active。原后台任务标题导航保持不变。活动映射沿用既有 tracker，不新增工具猜测；未知工具和缺失的消息窗口可能只能给出通用 fallback，不保证持续进展。

验证：通过 `./scripts/test_unit.sh` 运行定向 36/36，再运行一次全量 751/751（87 suites）；主线程独立全量复跑和设备构建也通过，并完成 iPad/iPhone 原位安装、启动。新增四项测试覆盖具体活动、通用 fallback、仅后代、过期拒绝、明确状态优先及语音去重。已有 UI 测试选择器改为状态文字，避免依赖不再重复暴露给读屏的装饰灯；本次未执行 UI runner。日志：`tmp/composer_activity/targeted-unit.log`、`full-unit.log`、`device-build.log`。

### 2026-10-14 — 独立审查 M1–M3 与最终呈现收敛

M1：按 SSE `event.directory`、已加载元数据或快照 directory 保存状态来源范围。未知 active 只在同 scope 且新鲜时阻止蓝，跨 project 的旧 busy 不再全局污染。成功完整快照覆盖当前 scope 的已加载 ID、已记录未知 ID 和返回 ID；缺项可收敛为 idle，逐项 revision 保留请求后新到的 SSE，不补载全树。

M2：断线或新连接 epoch 递增 pending revision，并释放两类 GET 的逻辑槽，保留旧 pending 显示等待新快照。旧响应没有写入资格，旧 defer 不能清新槽；无 current 的同 host 重连照常同步。测试覆盖 permission/question 各自的旧 GET 悬停、新重连快照成功、旧结果最后返回，以及另一个新请求仍在途时的槽所有权。

M3：可见前台界面增加独立的 5 秒轻量过期 tick，与网络 await 分离；不发网络请求，不逐帧重算。正常主线程调度下，60 秒确认在随后一次 tick 变为 unknown。可控时钟测试在 status GET 持续悬停时推进至 61 秒，确认撤绿、保留黄红及待同步提示，网络请求数保持 1。

用户后续真机决定：浅色绿色统一为 Android 同值 `#167C45`，深色 `#4CBF82`、iOS 6/8pt、2.6 秒 0.40–1.0 不变，不再按旧低谷 3:1 目标擅自加深。列表正常自身执行只显示灯，后代以分支图标加数字呈现，0 不显示，读屏仍提供完整本地化说明。composer 不新增后代数量或重复执行文案，仅保留灯、重试/待同步/必要语音状态；原后台任务导航保留目标标题与点击动作。呈现读取结构化字段，不解析 summary 字符串。

验证：M1–M3 定向 31/31，随后一次全量 746/746；最终呈现改动新增断言后定向 32/32。主线程最终全量复跑 747/747，并完成设备构建及 iPad/iPhone 原位安装、启动。日志位于 `tmp/session_indicator_review_fixes/targeted-unit.log`、`full-unit.log`、`targeted-final.log`；设备构建日志 `device-build-final.log`。没有重跑 UI runner。最新紧凑呈现与配色尚待用户真机验收；已有截图记录的是此前版本。独立审查前的问题与旧验证过程保留在下方历史记录，不作为当前规则。

### 2026-10-14 — Session 单灯与来源级确认（初轮历史记录）

当前有效合同在 [mini PRD / RFC](features/session_row_indicator/design.md)，视觉草图同步为 [mockup](features/session_row_indicator/mockup.html)。历史三态与祖先独立查看规则已替换：先按 source 自身的 lastViewedAt 过滤红蓝来源，再上卷。查看子只减该来源，查看父不确认所有后代。绿优先蓝，黄红盖绿时保留中性执行摘要，当前 session 仅豁免蓝。

可信状态由逐项确认时间与 SSE revision 支撑。快照请求捕获 host/project/revision，显式传 directory，成功且同范围才以缺项确认 idle；同值 SSE 也阻止旧快照回滚。断线或 60 秒未确认时不绿不蓝，保留黄红并显示状态待同步。可见前台界面共享单在途状态同步，每 30 秒校验，避免心跳正常而漏 idle 后永久绿。无 current 的重连也同步两类 pending；回复与 SSE 更新使旧 pending 快照失效，切 host 丢弃旧响应。

呼吸使用独立绿色 token 与 Core Animation 图层，共享 2.6 秒相位。根据后续真机反馈，opacity 从初版 0.75–1.0 扩大为 **0.40–1.0**；Reduce Motion 常亮，离屏/后台停止。状态树不参与逐帧动画。保留浅色 `#14733F` / 深色 `#4CBF82`，不是 success token。新幅度的 0.40 低谷在浅灰/深灰选中底约为 1.76:1 / 2.21:1，峰值约为 4.80:1 / 6.66:1；不再声称整个呼吸周期都满足 3:1。

后续收敛：灯列移到完整文字 VStack 外，与标题、时间及运行副文字整体垂直居中，无绝对 y 偏移；保留原 chevron、缩进及 44pt 触控区。iOS 维持 6/8pt，Android 5/6dp 作为平台光学适配差异记录，语义和动效一致。删除 SSE 干净 busy→idle 自动清除已提交 `failedAt` 的路径，旧失败只能通过来源级查看确认；真实 APIClient 非 2xx 权限回复已验证抛错并保留 pending/revision。

范围限制：只保证已加载的父链；无法归属的 active ID 保守阻止蓝。离线期间完全漏掉的失败尚不能从历史消息恢复。REST idle 不清旧失败，主动 abort 不宣称成功。未执行任何设备安装、服务重启或 Git 写操作。

验证结果：`./scripts/test_unit.sh` 最终全量 742/742（87 suites）通过，包含本功能 28 项测试。定向 UI 曾因选择器把可折叠行误当作 Other 失败（实际为 Button），修正为类型无关后，串行执行的浅/深色列表→composer→断线两项用例全部断言通过。两次直接串行运行仍在测试结束后的 Xcode 结果收集阶段挂起，限时终止；没有完整成功的 UI xcresult，不能将其报告为 runner 通过。运行中还报告了进入现有 Chat 时的状态更新 warning，尚未定位，不据此宣称 UI 无警告。

后续最终验证：`./scripts/test_unit.sh` **743/743** 通过。仅再跑一轮 75 秒硬上限的串行 UI：浅/深两项用例均通过，新增五种行的灯中心与完整文字块中心误差 ≤1.5pt、灯在文字左侧、chevron 44×44pt 断言；用例约 26 秒结束，runner 仍未正常收集结果，按上限终止且不再重跑。日志为 `tmp/session_indicator_followup/unit-test.log`、`ui-test.log`；新截图为同目录 `light-list.png`、`dark-list.png`。

Chat warning 已定位：短时诊断日志在旧 `ChatComposerTextView.updateMarkedTextState` 的 `hasMarkedText` 绑定赋值前后包夹记录到 SwiftUI warning。证据为 `tmp/session_indicator_followup/warning-events.log`；临时诊断代码已移除，`ChatComposerTextView.swift` 与 HEAD 无差异。新状态派生 getter 不写 Observable；不扩改旧桥接系统。上段“尚未定位”仅为初轮历史状态。

离线视觉证据在 `tmp/session_indicator_evidence/`：`light-list.png`、`dark-list.png`、`light-composer.png`、`dark-composer.png`、`reduce-motion-list.png`、`dark-disconnected.png`。已逐张读回，确认黄红绿蓝混排、原有 chevron/缩进、选中底、composer 灯位及断线无绿无蓝；无用户会话数据。Reduce Motion 图使用 debug fixture 注入相同的动画禁用分支，系统设置路径另有纯策略测试；未做物理设备验证。单测输出保留于同目录 `unit-test.log`，包含现有工具链的 isolation warnings 与偶发“command exit 0 but no further output”诊断，最终测试汇总通过。

### 2026-10-08 — 主会话 idle 时后台 subagent 仍运行，UI 不显示

此段为历史记录；其中独立后代呈现与状态配色已由 2026-10-14 单灯合同取代。

- **现象**：把任务派给 background subagent 后，父会话这一轮结束、状态变 `idle`，而 subagent 在它自己的子会话里 `busy`。会话列表父行显示 Idle，聊天页也没有任何进行中的迹象，看起来像什么都没在跑。
- **原因**：状态是按会话（runner）存的（`session/status.ts`：`idle` 时从 map 删除），父 runner 结束即父 idle；subagent 有自己的 runner。客户端两边都把 `sessionStatuses` 存成全局 map，子的 busy 数据拿得到，但呈现只到单会话一层：列表父行只读 `statuses[父.id]`，子行默认收起且在折叠的嵌套里；聊天页 `isBusy` 只看当前会话。
- **处理**：客户端派生「对话树聚合活动」，零服务端改动。`descendantBusyCountsBySession` 沿 `parentID` 把 busy 后代往上计数（不含自身），照抄既有的 attention 聚合机位。列表父行在自身非 busy、无 attention 时显示异构的次级信号（分支图标 + 中性色 +「N 个子代理运行中」，区别于自身 Running 的品牌蓝），并让这类树冒到列表顶部（折叠时也能发现）。聊天页在自身 idle 且有 busy 后代时，状态栏加一条独立「子代理正在运行」段，单条显示子会话标题、多条显示计数，点按复用 `openReferencedSession` 跳到该子会话；不占用 turn stopwatch 与 interrupt（那属于子会话自己的时钟）。文案经 AGY（gemini-3.8-flash-high）起草。
- **测试**：`SessionTreeTests` 新增 `descendantBusyCountsRollUpAndExcludeSelf` / `...HandleRetryAndIgnoreIdle` / `...IgnoreBusySelfWhenNoChildren` / `descendantBusySessionsSortAheadOfNewerSessions` / `sessionDescendantBusyCountsReadGlobalStatusMap` / `runningDescendantSessions...` 6 条。Android 侧 `SessionTreeTest` 有对应 6 条（`./gradlew testDebugUnitTest` 绿）。

### 2026-09-29 — 切 session 再切回来，聊天区停在对话中间

- **现象**：切到别的 session 再切回来，聊天区不滚到对话最底端，而是停在中间某条消息，要手动往下翻很久才能回到最新消息。
- **原因**：聊天 `ScrollView` 是跨 session 复用的同一个 SwiftUI 身份，`selectSession` 替换 `messages` 时底层 UIScrollView 保留旧 session 的 `contentOffset` 作为新内容的起始位置（旧 session 内容长时，落点正好在对话中间）。唯一的回底端路径是反应式链条「`scrollAnchor` 变化 + `isNearBottom` 门 + 50ms 延迟 `scrollTo`」：切换时 `onChange(currentSessionID)` 只是乐观地把 `isNearBottom` 置 true，寄望下一次 `scrollAnchor` 变化带滚。若异步 load 落地后的那一次 `scrollTo` 没有真正到底（大量内容同事务布局、偏移被 clamp 到当时已知尺寸），75ms 的底部 marker 测量随即把 `isNearBottom` 翻成 false，之后所有自动滚动被 `guard` 挡掉且无重试，视图就钉死在旧偏移量上。
- **处理**：给每个 session 的滚动视图全新身份——`ScrollView` 链尾加 `.defaultScrollAnchor(.bottom)` + `.id(state.currentSessionID)`。切 session 时整个滚动视图重建，初始位置由默认锚点固定在底部（iOS 17+，deployment target 17.0）；既有反应式跟随机制（`isNearBottom` + `scrollAnchor`）保留，继续负责流式更新时「用户在底部则跟随」。正面副作用：identity 变化触发 `onDisappear`，切换时取消残留的 pending scroll / visibility task，消除跨 session 的滚动任务竞态。
- **副作用**：① 内容比屏幕矮时贴底显示——短 session（1–2 条消息）从顶部显示变为贴底（标准聊天行为）；空状态（无 session / 无消息 / busy 占位）用 viewport 高度 frame（`emptySessionStateView(viewportHeight:)`）保持原顶部外观。② 行级 `@State`（thinking 卡片 / tool calls 展开态）切走再切回后重置为收起。
- **测试**：新增离线 fixture `UITEST_SESSION_SCROLL_FIXTURE`（`SessionScrollFixture.swift`：40 turn 长 session + 短 session，`APIClientProtocol` stub 提供 `selectSession` 全链路数据，不走网络）。`SessionScrollAnchorUITests` 2 条：长 session 首屏渲染在底部（frame 断言最后一条 user 消息在屏内、第一条在屏外）、切短 session 再切回长 session 后落在底部（即本现象的回归用例）。既有 `ToolCardsUITests`（依赖 launch 自动滚底）回归通过。

### 2026-09-27 — 后台 subagent 回执渲染为 TaskNotificationCard

- **现象**：服务端把后台任务完成结果注入成 synthetic user message，正文是 `<task>` XML。客户端没解码 `synthetic`，这段回执被画成蓝色用户气泡里的原始 XML。
- **处理**：`Part.synthetic` 用 `decodeIfPresent` 解码。`TaskNotificationParser` 用 range 定位最外层信封，嵌套尖括号不误切。解析成功的 synthetic text 渲染为卡片：状态图标 + 本地化状态 + 去掉英文前缀后的任务标题，结果走既有 markdown 路径，≤500 字符默认展开。展开后可打开子代理会话，复用 `selectSession`，目录不一致时切 project directory；会话不存在走 `sendError`。复制回执时复制结果正文。这类消息不显示 Edit-from-here。
- **测试**：`TaskNotificationParserTests` / `TaskNotificationRenderingTests` 16 条；`UITEST_TASK_NOTIFICATION_FIXTURE` 覆盖展开与跳转。长结果的跳转按钮在首屏外，UI 测试展开后上滑再点。

### 2026-09-26 — Grok 不显示 quota pill

- **现象**：选中 `xai/grok-*` 时 toolbar 没有 quota pill，GPT / GLM / Ollama 有。
- **原因**：pill 的显示条件是 `primaryQuotaKey != nil`。映射只覆盖 `openai` → `codex/5h`、`zai-coding-plan` → `glm/5h`、`ollama-cloud` → `ollama/5h`。`xai` 落到 default，返回 nil，按钮整段不渲染。Dashboard `/api/v1/quotas` 里这条窗口是 `provider=grok`、`label=Weekly`。
- **处理**：`xai` 映射到 `grok` / `Weekly`。首选窗口不在快照里时，改用该 provider 实际有的窗口。进入 Chat 就拉取，不等点击。有数字显示百分比；还没有数字时只显示窗口名，不画 `--`。一小时内成功拉取为品牌蓝，超过一小时或刷新失败为灰色。详情页 provider 名补上 Grok。非强制刷新的 60 秒去重不变。

### 2026-09-21 — 模型短名单左手柄排序松手不生效

- **现象**：Settings → Models 每行左侧 `line.3.horizontal` 能抬起，松手后顺序不变。
- **原因**：排序挂在 `List` row 的 `.onDrop` 上。同列表内部的 drag session 到不了 `ShortlistDropDelegate`，`dropEntered` 不跑，`moveShortlist` 不会被调用。provider 类型（`public.utf8-plain-text`）和 `UTType.plainText` 也不一致。
- **处理**：去掉 `onDrag` / `onDrop`。左手柄改成 UIKit pan，拖动期间只移动预览、不改数据；松手按位移 / 行高算目标下标，一次调用 `moveShortlist`。左滑删除保留。
- **测试**：`ShortlistReorderMath` 半行阈值、越界夹紧、以及和 `moveShortlist` 的 destination 约定。真机拖放待手动验收。

### 2026-09-21 — 删除生产代码里已死的硬编码默认模型列表 `modelPresets`

- **背景**：2026-08-24 起 chat picker 改读用户自管 `modelShortlist`（本地持久化，`pickerModelPresets` = `modelShortlist.map(asPreset)`），settings catalog 改为从 `/provider` registry 实时拉取（`catalogModelPresets`）。`AppState.swift` 的硬编码默认数组 `modelPresets` 在生产代码已零引用，仅被单测当作 seed fixture。
- **处理**：删除 `AppState.swift` 的 `modelPresets` 数组（保留 `selectedModelIndex` 默认值及全部 live 逻辑）。测试 seed 集中到 `TestDoubles.swift` 的共享 fixture `testSeedPresets`（内容与原数组逐字节一致），`SessionFlowTests.makeState` 与 `AIUsageQuotaTests` 改为 `addModelsToShortlist(testSeedPresets)`。
- **单测**：3 条测「默认 preset 列表」行为的废弃用例（`defaultSelectionUsesGemini37Flash` / `defaultPresetsIncludeDeepSeekLocal` / `defaultPresetsExcludeRemovedGPTVariants`）删除；3 条 aging 用例（legacy GLM / GPT / Kimi 映射）保留，断言从 `state.modelPresets[...]` 改为 `state.pickerModelPresets[...]`（seed 后逐位等价）。顺手修正 `ModelsTests` 遗留测试名 `grok46ShortName` → `grok47ShortName`（用例体早已是 4.7）。
- **影响**：无运行时行为变化，纯死代码 + 测试清理。`xcodebuild test` 需串行跑（共享 DerivedData）。

### 2026-09-21 — Grok 4.7 模型 preset 升级

- xAI 发布 Grok 4.7，按 2026-08-14 的 4.5→4.6 升级先例处理：尾部 `Grok 4.6` / `xai/grok-4.6` preset 升级为 `Grok 4.7` / `grok-4.7`（`AppState.swift` 模型列表、`ModelPreset.suggestedShortName` 同步改名，不加 canonical 遗留映射）。
- 测试同步更新：`ModelShortlistTests` / `ModelsTests` / `SessionFlowTests` 中的 `grok-4.6` / `Grok 4.6` 全部改为 4.7，三个 suite 定向 `xcodebuild test` 通过（iOS Simulator）。
- 不涉及 preset 顺序、数量或其他模型条目。

### 2026-09-13 — 文档归档落位：Markdown Web Preview 子文档

- **问题**：`.gitignore`（第 67–70 行）、`docs/README.md` 的 archive 索引、主 PRD §4.3.5、主 RFC §7.5 都指向 `docs/archive/2026-06_markdown_web_preview_prd.md` / `_rfc.md`，但两份子文档实际还留在旧路径 `docs/Markdown_Web_Preview_PRD.md` / `_RFC.md`。旧路径不匹配 ignore 规则，所以它们既没进 git、也没被忽略，长期以 untracked 形式挂在 `docs/` 根下。2026-08 那次只做了「合并进主 PRD/RFC + 写 ignore 规则 + 写文档说明」，文件移动没执行，`docs/archive/` 里其实没有这两个文件。
- **处理**：把两份文件移到文档指定的归档路径，正文零改动（mtime 仍为 2026-06-14）。落位后 `git status` 干净，上面几处引用全部指向真实存在的文件。
- **含义**：两份文件仍按既定策略 untracked + gitignored，**不随仓库分发**。canonical 决策在主 PRD §4.3.5 / 主 RFC §7.5，决策过程在本文件 2026-06-14 条目。

### 2026-09-12 — LLM throughput 显示（per-message 脚注 + Context sheet）

- **动机**：想看 LLM 工作时的真实生成速率（"x 秒生成 y 个 token"）。在 live server（4096）上实测确认：每条 assistant 消息（= 一个 LLM step）已带 `time.created` / `time.completed` / `tokens`。纯客户端可算，server 零改动。~~相邻 step 间隔仅 1–3ms、单步耗时跟随 output token 数而非 tool 数量——说明该窗口是干净的 LLM 生成时间（tool 执行落在 step 之间，不计入）~~ → **该判断 2026-09-13 证伪，见下方修正段**。
- **口径**：分母 = step 的 wall-clock（`completed - created`，含 prefill + 生成 + **tool 执行**）；分子 = `output + reasoning`（模型实际吐出的 token，不含 input/prefill，也不含 cache read/write）。`completed` 为 nil（生成中）、窗口为 0 或 token 为 0 时不出数。
- **实现**：
  - `Message.generatedTokens` / `Message.throughput` / `Message.throughputLabel`（`Models/Message.swift`）：核心计算；label "≥10 取整、<10 一位小数"。
  - 每条 assistant 消息 footer（`MessageRowView`）：`provider/model` 后追加 ` | X t/s`；生成中只显示 model（无 completed 时间戳）。
  - Context sheet（`ContextUsageView`）顶部新增 Throughput section：session 级平均速率（总 token / 总 LLM 时长）、生成 token 数（output+reasoning）、生成总耗时。
  - L10n 新增 5 个 key（en/zh）。
- **测试**：新增 12 个单测——`MessageThroughputTests` 10 个（basic / 含 reasoning / 生成中 nil / 零窗口 nil / 无 token nil / 缺 tokens 字段 nil / 负窗口 nil / label 整数 / label 小数 / label nil）+ `ContextUsageThroughputTests` 2 个（session 聚合并排除生成中 / 无已完成 step 时 nil）全过；全量单测回归 427/427（signed build）。
- **Review**：GLM-5.3 subagent 一审 approve-with-nits，无 correctness 问题；据 review 收敛两处：throughput 数字格式抽成 `Message.throughputText` 单一实现（footer 与 sheet 共用，避免漂移）；sheet 的 "Output tokens" 标签改为 "Generated tokens"（因口径是 output+reasoning，避免与 Tokens section 的 Output 行混淆）。
- **SSE 扩展：best-effort decoding（2026-09-12 追加，2026-09-13 收敛为 decoding-only）**：
  - 背景：单一 general throughput 把 prefill 和 decode 揉在一起（分母 `created→completed` 含 prefill）。目标是拆出一个纯生成速率。
  - 数据源：server **不持久化 first-token 时间**（`message-updater` 只写 `created`/`completed`），所以历史消息算不出纯 decode；但实时 SSE 流有逐 token 的 `message.part.delta`（`field`/`messageID`，无 server 时间戳）和 `message.part.updated`（part 创建/收尾、step-finish 带 `tokens.output`）。
  - **best-effort 口径**：只看"是否观察到 SSE"。观察到就给 decoding，没观察到（翻历史 / 重启 / 纯 REST 加载）就不给，footer 只留 general。
  - **时钟**：全部用 client 接收时间（firstVisible=首个可见 token 到达、lastVisible=最后一个可见 token 到达），避免 server/client 时钟 skew（SSH 远端场景）。decoding = `tokens.output` / (lastVisible - firstVisible)；分子只算 output，prefill 与 reasoning 都落在窗口之前被排除，tool 执行落在窗口之后被排除。step-finish 的到达时间**不**参与窗口（它在 tool 跑完之后才到），只提供 `tokens.output`；只观测到一个可见 token（窗口宽度为 0）时不出数，不编造。
  - 实现：`MessageStore.StepTiming`（per assistant messageID，`firstVisibleAt`/`lastVisibleAt`/`outputTokens` + `decode`/`decodeLabel`）；`handleSSEEvent` 新增 `message.part.delta` case、`message.updated` 建 step 条目、`message.part.updated` 收 delta 与 step-finish；`stepTimings` **不**随 `resetStreaming()` 清空（那在每条 message 更新都会触发，含本 step 自身），改为 session-scoped clear（`clearCurrentSessionViewState` / `removeTimings(forSession:)`）时清理。footer（`MessageRowView`）：`provider/model | <general> t/s | <decode> t/s decoding`，最后一段仅在 SSE 观察到时出现。
  - **TTFT 已删除（2026-09-13）**：原设计在 footer 里带 `TTFT: 3.2s`（firstVisible - stepStart）。实机跑下来这条几乎从不出现（客户端看到 assistant `message.updated` 与首个 token 到达之间的窗口不可靠，且它不影响使用者要的"真实生成速率"），按"没用的东西不留"删掉：`StepTiming` 去掉 `stepStart` / `ttft` / `ttftLabel`，footer 去掉该段，相关单测一并删除。`recordStepStart` 保留，作用改为"标记这个 step 从开头就被观察到"，仍是 decoding 窗口的前置条件。
  - 测试：SessionFlow 三条（SSE 流捕获：reasoning delta 不进可见窗口、tool-input delta 建立窗口且 step-finish 不移动窗口右端、非当前 session 忽略）+ `StepTimingTests`（decode 计算与 label、窗口两端/宽度为 0/token 缺失各 nil 边界）。
  - **已知边界**：decoding 仅当前 app 会话内、观察到流的那一步有效；重启或纯历史消息回退为 general only。若需历史回溯纯 decode，必须 patch server 给 assistant 消息加 first-token 时间戳并落库。
- **已知边界**：~~tool 耗时本次不做（用户明确不感兴趣）；实时 SSE 带 tool 时间戳，但持久化 history 的 V1 message list 不存 tool `time`，故历史无法回溯 tool 耗时~~ → **2026-09-13 更正：tool part 的 `state.time` 在持久化 payload 里存在（本地 DB 全量 2 万+ tool part 均有 start/end），且必须从分母里扣掉，见下方修正段**。
- **合并**：PR #165（分支 `feat/llm-throughput`）。

#### 2026-09-13 修正：tool 执行时间在 step 窗口内，必须从分母扣除

- **触发**：实机跑出"LLM 输出了一个很大的 write tool call，但 throughput 特别低"。
- **结论：分子没问题，tool call 的 token 一直在算。** `output` = provider 的 output tokens − reasoning，模型为 tool call 生成的 JSON 参数属于 output tokens。用本地 OpenCode DB（`~/.local/share/opencode/opencode.db`）复核：910 个 tool part 中 901 个的所属 step `tokens.output` 与 tool input 体量一致（其余 9 个是 `shell`/synthetic 路径，output 恒为 0）；write 类最大样本 5426 字符 input 对应 2748 output tokens。所以"没算 tool token"是误诊。
- **真因**：分母 `created → completed` **包含 tool 的执行时间**。两个 server 路径都如此：legacy processor 在 stream 内执行 tool、`completed` 在 tool 结束后才写；V2 runner 先 `awaitToolFibers` 再发 `SessionEvent.Step.Ended`。实测证据：`msg_085d6384a001` 的 bash tool 跑了 417,204ms，step 窗口 419,309ms，output 63 tokens → 显示 0.1 t/s；`msg_dbd74d5d0001` 的 write tool 跑 48,345ms，step 窗口 56,157ms，529 tokens → 显示 9.4 t/s（扣掉 tool 时间应为 67.7 t/s）。
- **修复（客户端，仍零 server 改动）**：
  - `PartStateBridge` 解析 `state.time.start/end`，`Part.toolRunSeconds` / `MessageWithParts.toolRunSeconds` 汇总；`Message.throughputExcludingToolSeconds` = `generatedTokens / (stepSeconds - toolRunSeconds)`（tool 时间 ≥ 窗口时回退原始窗口，不产生负分母）。
  - footer 与 Context sheet 的 general 数字都改用扣 tool 后的口径；sheet 的 session 平均同样逐 step 扣除。
  - SSE decoding 窗口的右端点从"step-finish part 到达"改为"最后一个可见 delta 到达"（step-finish 在 tool 跑完之后才到，用它收尾等于把 tool 时间加回 decode）；同时 tool-input delta 记入可见 token，使"只输出 tool call、没有正文"的 step 也能算出 decoding，而不是只剩被 tool 时间污染的 general。
  - `StepTiming.firstTextAt` 更名 `firstVisibleAt`，新增 `lastVisibleAt`；TTFT 相关字段（`stepStart`/`ttft`/`ttftLabel`）随后删除，见上节。
- **残留边界**：persisted 口径仍含 prefill（历史数据无法拆出首 token 时间），SSE 观察到的 step 才能给出纯 decode 速率；Context sheet 的 session 平均只覆盖当前已加载的消息（分页外的历史不计）；tool 时间缺失（running、老 payload）时回退原始窗口。
- **测试**：`MessageThroughputTests` +3（扣 tool / tool 时间超窗口回退 / 运行中 nil）、新增 `MessageToolTimingTests` 3 条（state.time 汇总、缺 timing 为 0、running 无 end 不计）、`ContextUsageThroughputTests` +1（聚合扣 tool）、`StepTimingTests` +2（decode 用 lastVisibleAt 收尾、tool-only step 有窗口）、`AppStateFlowTests` +1 并改写既有 1 条（tool-input delta 建立窗口、step-finish 不移动窗口右端）。**聚焦 5 个 suite 29 条全过**（Xcode 27 beta + iOS 27.0 模拟器，`test-without-building`）。
- **测试环境坑**：`/Applications/Xcode.app`（26.6）缺 iOS platform 组件，iOS 模拟器 destination 全部不可用；Xcode 27 beta 能跑，但 `AIUsageQuotaTests.swift` 与 beta 的默认 isolation 不兼容（actor 无法 conform 被推断为 global-actor-isolated 的 protocol），跑测试时临时移出该文件、跑完复原，未改动其内容。

### 2026-09-10 — iPhone 文件预览左缘右滑关闭

- compact-width Chat 里，点文件 tool call 打开的 docked `ChatInlineFilePreview` 除 toolbar `xmark` 外，可用标准 iOS 返回手势关闭：从屏幕物理左缘起手、向右拖够距离。
- 几何与 session list 打开手势共用 `EdgeSwipeGeometry`（左缘 32pt、横向 ≥ 72pt、纵向漂移 ≤ 56pt），`FilePreviewEdgeSwipeBehavior` / `SessionListEdgeSwipeBehavior` 两个入口；regular/iPad 中间栏预览不启用。
- 手势条叠在预览内容区（导航栏 xmark 与底部 composer 不覆盖）；条本身 `.ignoresSafeArea(.container, edges: .horizontal)`，意图是横屏刘海侧也从物理左缘起手，而不是从安全区 inset 后的内容左缘起手。竖屏已真机确认；横屏尚未验证，若失效则补一层 flexible leading frame 再 ignoresSafeArea。
- Markdown Web Preview 的 `WKWebView` 会吃掉 SwiftUI `Color.clear` overlay 的 hit-testing，左缘 `DragGesture` 根本收不到 began。关闭条改为 UIKit `UIView` 抢左侧 32pt，并打 `FilePreviewSwipe` 日志（appear / touchBegan / began / changed / ended+decision / xmark）。关闭方向是**从左缘向右滑**，向左滑会记 `swipedWrongDirection`。
- 真机 log：`touchBegan x=7` 已在 32pt 条内，但 `UIPanGestureRecognizer` 的 `.began` 发生在手指已右移到 `startX=73` 时，用这个点做左缘判定会得到 `startTooFarFromEdge`。改成按下坐标做 origin，位移用当前点减按下点。
- 代价：最左侧约 32pt 是关闭手势保留区，该条内的代码横向滚动 / 图片平移不可达，这是有意为之。
- 测试：`FilePreviewEdgeSwipeBehaviorTests`（合法右滑、非左缘、过大纵向、过短横向、反方向左滑 decision）。

### 2026-09-07 — SSH 密钥 fail-closed（issue #161）

- **背景**：issue #161 报告设备 Ed25519 密钥对会被静默重新生成：私钥 Keychain 读取瞬时失败（设备未解锁时的 `errSecInteractionNotAllowed`）会让 `ensureKeyPair()` fail-open，烧掉旧身份并覆盖公钥缓存，服务端 authorized_keys 随之失效；加剧因素包括 `KeychainHelper` 未设 `kSecAttrAccessible`（默认 WhenUnlocked）、save/load 忽略 OSStatus、连接与视图热路径调用会生成的函数。
- **修复（read/create 分离）**：新增只读 `getKeyPair()`——永不生成，先从私钥派生公钥校验缓存一致性（不匹配以私钥为准修复缓存），Keychain 暂不可读抛新错误 `SSHError.keyUnavailable`，私钥确实不存在抛 `.keyNotFound`；`ensureKeyPair()` 收窄为仅引导使用，仅在 Keychain 返回 `errSecItemNotFound`（条目真正缺失）时生成，其余错误抛 `.keyUnavailable` 且不触碰已存密钥；`rotateKey()` 保留生成权限（用户显式触发）。
- **调用点改写**：`connect()` 的 `_ = try? ensureKeyPair()` 改为 do/catch 显式传播，密钥错误时 disconnect 并进入 `.error`（fail closed）；视图侧 `generateOrGetPublicKey()` 更名为 `readPublicKey()` 并改走 `getKeyPair()`（Settings onAppear 预取、公钥 sheet、三处 Copy 公钥），瞬时失败复用既有错误 UI 提示解锁设备。
- **Keychain 加固**：Keychain 条目统一设置 `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`（私钥与密码/token 共用同一写入路径；首次解锁后锁屏也可读，支持重启后后台连接，且不随 iCloud Keychain 迁移）；`KeychainHelper.save/load/delete` 全部传播 OSStatus，`loadData` 仅在 `errSecItemNotFound` 时返回 nil（区分"不存在"与"读取失败"）；`save` 改为 update-then-add 且仅在私钥写入校验通过后才写 UserDefaults 公钥缓存。
- **Rotate 加固（review 后补充）**：`rotateKey()` 不再先删后生成，改为先生成新密钥并用 update-then-add `savePrivateKey` 原地覆盖，保存成功后才更新公钥缓存——保存失败时旧身份保持不变；Settings Rotate 回调的错误改为写入 `publicKeyLoadError` 提示用户，不再静默吞掉。
- **测试隔离**：`SSHKeyManagerTests` 标注 `@Suite(.serialized)`（与同文件 `HostProfileTests` 一致），避免多条测试并发修改共享 Keychain/UserDefaults 状态造成 flake。
- **验证**：build 通过（xcodebuild build，指定 simulator destination）；`SSHKeyManagerTests` 定向 7/7 通过（2 既有 + 5 新增：getKeyPair 不铸造、bootstrap 幂等、派生修复过期缓存、KeychainHelper update-in-place/delete、hasKeyPair 生命周期）；全量 451 个测试 443 通过 / 4 失败 / 4 跳过，失败全部为 UI fixture 测试（CarMode/AIUsageQuota/SpeechStrategies/ToolCards），在干净基线上复跑同样失败，属本机环境预存 flake，与本次改动无关。注意：本机跑 Keychain 相关测试必须去掉 `CODE_SIGNING_ALLOWED=NO`（未签名宿主 app 无 Keychain entitlement，报 -34018）。

### 2026-08-24 — 本地 model shortlist（PR #149，related #99 / #144）

- 官方 picker 的可见性在桌面 persist，`/provider` 与 `/config/providers` 都是完整目录。iOS 在本机做 shortlist：Settings → Models 从已连接 chat-capable catalog 搜索添加，左滑删除，左边手柄排序，点行改 toolbar short name。
- 聊天栏 Model & Agent 只渲染这份名单、同一顺序。空名单和「到设置里编辑」都会跳到 Settings 并高亮 Models。
- 已连接的自定义/本地 provider（如 `ollama`）会出现在 catalog 里；不再靠写死 preset 发版。
- Add Models 页只负责批量加入（Cancel / Add）。删除回 shortlist 左滑。

### 2026-08-24 — 确定性 messageID + 行内发送失败横幅（supersedes #89，closes #81）

- **背景**：issue #81 报告 OpenCode 1.15 `prompt_async` 因缺 `messageID` 触发 `SQLITE_CONSTRAINT_NOTNULL` 静默失败。上游已修复（`input.messageID ?? MessageID.ascending()`，实测 1.18.16 接受旧 payload），但两个问题仍在：optimistic 消息双 ID 对账靠文本/时间戳启发式；异步失败（204 后 turn 崩掉）UI 无限等待、零反馈。
- **cherry-pick PR #89（guyq1997）并适配**：`promptAsync` 带 `messageID` + `directory` query；`createSession` 补 `directory`；`makeServerID(prefix:)` 生成 `msg_<uuid>`。偏离原 PR：砍掉 `partID`——client 不消费 part id，且 `part_` 前缀不符合现 server `PartID` schema（要求 `prt`）。
- **确定性 ID 对账**：optimistic 行直接用发送给 server 的真实 `msg_` id；`loadMessages` 删除文本归一化/plugin 前缀 hasSuffix/60s 时间窗/`keepPending` busy 门控（~34 行），改为 `MessageStore.pendingOptimisticMessageIDs` 纯 ID 成员对账；server 落库后 pending 自动收敛，失败行保留文本供复制重发。
- **行内失败横幅（不弹窗）**：同步失败（HTTP 抛错）保留 optimistic 行 + 行内红字横幅，替代旧 `sendError` 弹窗路径；异步失败（SSE `session.error`，此前落入 `default: break` 静默丢弃）命中当前 session 时标记 pending 行失败并 `loadMessages` 对账，reason 取 error.name + 首个非空行（截断 300 字符）。assistant 行级错误仍走既有行内横幅（`errorMessageForDisplay`），互补不重复。
- **端到端验证**：本地 origin/dev 临时 server 实测——带确定性 messageID 的 payload 落库 id 与 client 一致；无 API key 场景 server 发出 `session.error`（`ProviderAuthError`）且 wire 形状与解码一致。
- **测试**：新增 8 个（ID 去重/保留、确定性 ID 发送、同步失败横幅、session.error 命中/他 session 过滤/无 pending 行/undecodable 回退）；3 个启发式时代测试改写为 ID 语义；rollback 测试改为"保留行 + 行内失败"语义。

### 2026-08-14 — GLM 5.3 + Gemini 3.7 Flash + Grok 4.6 model preset upgrade

- 模型列表顶部 `zai-coding-plan` 的 GLM 从 `GLM-5.2` / `glm-5.2` 升级为 `GLM-5.3` / `glm-5.3`。`models.dev` 上 `zai-coding-plan` 已列出 `glm-5.3`，server 端无需注入。
- `ollama-cloud` 那行 `Ollama GLM 5.2` 保持不变，因为 `ollama-cloud` 上游暂未提供 `glm-5.3`。
- `canonicalModelPresetID` 新增 `zai-coding-plan/glm-5.2` 和 `zai-coding-plan/glm-5.3` 均映射到 `zai-coding-plan/glm-5.3`，让之前选中 GLM-5.2 的 session 平滑迁移到新 preset 而非掉回默认。原有的 `glm-5.1` / `glm-5-turbo` 遗留映射一并指向 `glm-5.3`。
- 同一 PR 顺带把默认模型 `Gemini 3.6 Flash` / `google/gemini-3.6-flash` 升级为 `Gemini 3.7 Flash` / `gemini-3.7-flash`（`models.dev` 已列出）。沿用上次 3.5 → 3.6 的模式，Gemini 不加 canonical 遗留映射，旧 `gemini-3.6-flash` 保存值按默认逻辑保持当前选择。
- 尾部 `Grok 4.5` / `xai/grok-4.5` 升级为 `Grok 4.6` / `grok-4.6`（`models.dev` 已列出）。`ModelPreset.shortName` 的 `Grok 4.5 -> Grok` 同步改为 `Grok 4.6 -> Grok`，不加 canonical 遗留映射。
- 移除 `GPT-5.6 Sol Fast` preset（`openai/gpt-5.6-sol-fast`），与 Android 客户端对齐。`canonicalModelPresetID` 将 `openai/gpt-5.6-sol-fast` 映射到 `openai/gpt-5.6-sol`，已选中该模型的 session 平滑迁移；`ModelPreset.shortName` 的 `GPT-F` 分支删除。Car Mode 内部协议使用的 `gpt-5.6-sol-fast`（`CarModeProtocol.model`）与 selector 无关，保持不变。

### 2026-07-31 — GPT Live Transcribe host integration

- New installations default to GPT Live Transcribe without overwriting a valid saved strategy. Chat now renders the Kit's accumulated GPT Live snapshots directly in the composer during recording; GPT Realtime remains finalize-only. The Kit dependency now uses exact release `0.4.0`.
- Settings now persists and displays the third `gptLiveTranscribe` strategy in a menu. Both GPT strategies use realtime transport and expose the custom prompt; existing valid saved values remain unchanged.
- Chat and Car snapshot strategy at Start and pass it into strategy-aware Kit sessions. Preserved retries route through the handle's originating strategy, while file retries keep their captured strategy.
- Realtime audio chunks now pass through one bounded ordered sender per capture; Stop/Cancel drains that worker before commit or preservation. Realtime finalization failures retain recoverable audio.
- Chat pending audio is keyed by its originating OpenCode session, and every start/finalization/retry callback is gated by attempt plus session ownership. A session switch now detaches an in-flight finalization without revoking ownership: success persists the completed transcript to the source session draft while leaving the destination composer unchanged, and failure preserves source-owned audio. The navigation snapshot is synchronous so it cannot overwrite a just-completed source transcript; background/explicit cancellation still aborts and preserves. Car uses a generation gate so New Session invalidates old permission, microphone, transcript, and request continuations without carrying old audio into the new session.
- Car retry state now distinguishes transcription retry from OpenCode request retry, so a transcription failure cannot resend the previous `carLastTranscript`.
- Validation: strict Swift 6 standalone runtime checks pass for source/destination draft routing, session-switch detach versus cancellation preservation, and ordered sender order/capacity/drain. Deterministic app tests cover switch-at-finalize completion and destination-draft isolation. The Xcode package reference now pins exact VoiceFlowKit `0.4.0`.

### 2026-07-31 — Markdown Web Preview native MathML

- Web Preview now bundles Temml 0.13.4 and converts `$...$` / `$$...$$` TeX to MathML inside markdown-it before DOMPurify. Parsing preserves escaped dollars, code spans/fences, and ordinary currency.
- DOMPurify no longer combines `ALLOWED_TAGS` with an overriding broad `USE_PROFILES`; the shell now uses one explicit HTML/SVG/MathML allowlist and sanitizes generated MathML in the same pass as the document.
- Headless verification covers inline/display math, `\\xrightarrow`, fractions, invalid TeX fallback, delimiter edge cases, and removal of undeclared profile-only tags. iOS fixtures add light/dark screenshot coverage for the arrow-heavy formula shape.

### 2026-07-30 — Pin VoiceFlowKit 0.3.0

- SPM 依赖从 bare revision 改为 exact SemVer `0.3.0`（`Package.resolved` 对应 merge commit `71b9fe6`）。
- iPhone 16 simulator build 通过；`SpeechRecognitionDefaultsTests` / `VoiceFlowKitIntegrationTests` / chat speech tests 通过。

### 2026-07-29 — OpenAI Realtime / Grok Batch 双录音策略

- VoiceFlowKit pin 初值为 `4a04d562965fe041b552570759ef6e419ab3b2d6`；后续改为 exact `0.3.0`。Settings 持久化 `OpenAI Realtime` / `Grok Batch`，Grok 模式隐藏 OpenAI-only prompt 但保留其值。
- Chat 与 Car 在 Start 时 snapshot strategy。OpenAI 维持 realtime session、PCM stream、heartbeat 与 recovery；Grok 只启动 AAC-LC M4A 本地录音，录音期不创建 ticket、WebSocket 或 heartbeat，Stop 后单次上传。
- Chat preserved-audio 与 Car failed-state retry 都保存录音产生时的 strategy；录音后修改 Settings 不会重新解释旧文件。离开活跃录音页面、进入后台或取消 finalization 时会使 in-flight Start/finalization/retry generation 失效，阻止延迟 permission/session/microphone 或 transcript callback 恢复隐藏录音和写回旧结果，并清理临时文件与 realtime session。
- VoiceFlowKit 同步修复 AAC/WAV finalize error 的 writer、buffer、临时文件与 audio session cleanup；package tests 12 个通过。
- 验证：iPhone 16 / iOS 18.4 build 通过；新增 strategy persistence/transport contract 与 VoiceFlowKit integration 共 6 个定向测试通过；Tool Cards UI 隔离复跑通过。全量 suite 的 voice 相关测试通过，但仍报告既有 `LayoutConstantsTests.splitViewFractions` 精确 `CGFloat` 比较失败；同轮 Tool Cards fixture 首跑失败、隔离复跑通过。

### 2026-07-24 — Chat 跨 Markdown block 文本选择

- 根因定位到 MarkdownUI 的 `BlockSequence`：一条 Markdown 消息会拆成多个 SwiftUI block view；iOS 的 `.textSelection(.enabled)` 只能在单个可选择 view 内工作，无法跨段落、列表和代码块扩展 selection。Chat 没有使用 WKWebView，也不是流式 DOM diff 问题。
- 保留现有 MarkdownUI 阅读渲染，避免回归 workspace 图片、表格、代码块和链接；user/assistant 消息菜单新增“选择文本”和“复制整条消息”。
- `Edit from here` 只显示在 user message；`Fork from here` 继续同时支持 user 和 assistant message，允许从任意 turn 分叉。
- “选择文本”使用单一只读 `UITextView` sheet，逐行清理 Markdown 行内标记，保留段落、列表和代码块的原始换行，再支持 iOS 原生跨行、跨段拖选；“复制整条消息”直接复制完整原始文本。
- 新增多 text part 拼接测试，确保一条消息的多个文本 part 使用空行连接，不再受 Markdown block 边界影响。
- 验证：iPhone 16 / iOS 18.4 build 通过；`MessageRenderingHeuristicTests` 7 个定向测试通过。

### 2026-07-19 — Health Quantification client capability

- Car Mode action 改为 tolerant typed union，保留 Maps，并新增 `health_quantification.export_all`；未知未来 action 不再让整条 structured speech 解码失败。
- 首次调用显示本地授权 sheet，支持仅这次、以后自动允许和取消；Settings 可撤销 Health export 自动授权。
- OpenCode 在打开 Health App 前写入 15 分钟 Pending；合法 callback 原子收敛到 6 小时 Outbox。重复、过期、损坏 callback 不产生第二条 continuation。
- Callback 先本地验收，不依赖 server 连接；continuation 使用记录的 Host、Car context 和 session，以及确定性 message ID + query-before-retry，不读取当前 Chat selection。
- 正式产品、实现和 wire contract 分别维护在 `docs/features/client_capabilities/prd.md`、`docs/features/client_capabilities/rfc.md` 和 `docs/features/client_capabilities/protocol.md`；canonical agent 入口为 `skills/client_capabilities.md`。
- 验证覆盖严格 parser、canonical handoff URL、store lifecycle、allow-once、原 session continuation、callback 停止语义和 permission fixture UI。固定 iPhone simulator `302F88CA-C2D3-4DC0-8E12-B3ED82D5A3C8` 的顺序 build 与全量 test 通过；352 个 Swift Testing tests 和 37 个 UI tests 通过，4 个 opt-in UI tests 按预期 skip。
- 真机 E2E 验收后收敛两处 UX：授权页三个短按钮改为等宽横排，英文最多在按钮内折成两行；callback continuation 进入 Car Mode 原有 `waitingReply`，显示红色“停止响应”主按钮，取消时同时 abort session 并删除对应 Outbox，避免后台已提交但前台看起来无事发生。

### 2026-07-15 — Session deep link 与 Agent 搜索链接

- 注册 `opencode://session/<session_id>`，使用严格 URI parser 拒绝未知 host、query、fragment、userinfo、port、非法 ID 和多层 path。
- cold/warm URL 与 Chat Markdown 点击共用 AppState router；连接恢复后用当前 Host 的 `GET /session/:id` 验证，成功后切换 project/session，失败保留原上下文。
- 后台和 Host 切换会使旧 resolve generation 失效，避免 SSH 重连前丢链接或旧 Host 响应污染新 Host。
- session list 刷新会保留当前已验证 session，避免历史目标落在 100 条窗口外后被覆盖；Files tree 使用目标 project directory 重新加载。
- 新增 parser/state tests、Markdown tap fixture 和 cold pending fixture；同时固定 UI suites 的 portrait 前置条件，消除 launch tests 遗留方向导致的跨测试污染。
- 产品行为和技术 contract 已分别并入主 PRD §4.2.7 与 RFC §4.4。Workspace private semantic-search overlay 已规定候选证据与 `[在 OpenCode 中打开](opencode://session/<id>)` 输出 contract。

### 2026-07-15 — Car session active 恢复与文档收敛

- 每个 Car turn 发送前检查持久化 session；若 `time.archived > 0`，客户端写入 legacy restore sentinel `-1` 后继续使用原 session。该行为不 fork、不复制历史，也不要求 archive-list server patch。
- iOS 按 `archived > 0` 区分 Active / Archived，因此恢复后重新出现在 iOS Active 列表。OpenCode Web 只接受 `archived === undefined` 的差异不纳入本功能保证。
- Car Mode 产品需求并入 `OpenCode_iOS_Client_PRD.md`，技术 contract 与验证证据并入 `OpenCode_iOS_Client_RFC.md`；删除独立 `car_mode_design.md`，避免三份文档漂移。

### 2026-07-14 — Car Mode 实现与 server history 修复

- Settings 新增 Experimental Features section，集中放置 AI Usage Dashboard 配置和 Car Mode 开关。Car Mode 默认关闭；开启后的 iPhone Tab 顺序为 Chat / Files / Car / Settings，关闭时不显示 Car Tab。iPad（包括 compact 窗口）和 Apple Vision Pro 不显示 Car Mode 或开关。
- Car session 按 host UUID + workspace 隔离，不复用普通 Chat 的 `currentSessionID`；持久化 session ID、最后处理的 assistant message ID 和 pending confirmation。
- 新增同步 structured prompt API，固定 `openai/gpt-5.6-sol-fast` + `build`；客户端只消费 schema 验证后的 `assistant.structured`。
- Apple TTS 显式使用 `.playback` + `.spokenAudio`，发送前关闭录音 audio session，修复 UI 显示朗读但声音可能留在 receiver/Bluetooth HFP route 的问题。
- 客户端 action allowlist 仅含 `open_navigation`，由 iOS 校验 typed destination/waypoints 后构造 Apple Maps URL。
- 普通 Chat 在 structured assistant 没有 text part 时显示 `assistant.structured.speech`，并新增 UI fixture 验证 Car history 可见。
- nested server commit `43a4a0e53` 修复 structured user message 的 `info.format` wire schema；schema/opencode 定向测试和 typecheck 通过。
- live 4096 已验证可读取目标 Car session 的完整 structured history；14 条消息和 3 条 structured assistant 均保留。
- 验证：固定 iPhone simulator `302F88CA-C2D3-4DC0-8E12-B3ED82D5A3C8`，`-parallel-testing-enabled NO`；327 unit tests、三个 iPhone Car UI tests、一个 iPad 隐藏测试和 visionOS simulator build 均通过。iPad 测试同时确认 Car 页面和 Settings 开关均不存在。
- 真机已确认 TTS 正常出声，live structured Car history 已可读取。Smart Home、邮件、iMessage、route-duration skills 仍未产品化或完成真实 E2E。

### 2026-07-13 — Car Mode feasibility 与设计

- 完成 Car Mode feasibility 设计，将驾驶语音入口收敛为 OpenCode iOS 内的独立模式；结论现已归入主 PRD/RFC。
- live OpenCode API 已验证：`system + format(json_schema)` 能返回 `assistant.structured`；同一 session 第二轮可复用上一轮目的地；tool 执行后仍可返回 structured final。
- 发现 production blocker：structured user message 持久化 `format` 后，message list endpoint 会在 `info.format` 输出校验时报 `OutputFormatJsonSchema` BadRequest。同步 `/message` 可做 UI/TTS spike，但历史恢复、Chat 查看和异步 exactly-once 处理前必须修复 server schema。
- live `skill` tool 当前未注册 workspace 的 Smart Home、邮件、iMessage 和地图 skills；产品化需正式注册 Car allowlist 或改为 typed tools，不能把通用 `read + bash` 当稳定权限边界。
- 产品边界：切到 Maps 或其他 App 后不承诺后台持续交互，但保留按 host/workspace 隔离的 Car session ID；切回后继续 append 同一个 session。

### 2026-06-18 — Image attachments Phase 1/2

- 范围按本轮决策收敛为前两阶段：发送相册图片 + 渲染历史 image/file part；不做 Files app、PDF/text 附件或 server-side upload。
- 协议：`Part` 增加 `mime` / `filename` / `url` / `source`；`APIClient.promptAsync` 支持 mixed text/file parts，图片使用 Web 同构的 `data:image/jpeg;base64,...`。
- Composer：新增 `PhotosPicker` 附件按钮和横向缩略图 strip；选择图片后本地转 JPEG，最长边 2048、quality 0.82、单图压缩后 5MB 上限；发送失败会恢复文本和附件。
- Optimistic UI：`appendOptimisticUserMessage` 可生成 text + file parts，用户发送后立即看到图片附件。
- 渲染：`MessageRowView` 对 user/assistant 的 `type == "file"` 都有显示路径；image part 显示缩略图并可点开 `ImageView` zoom/pan，非图片显示 fallback file card。
- 测试：新增 `filePartDecoding`、`appendOptimisticUserMessageIncludesImageAttachmentPart`、`sendMessagePassesImageAttachmentsToAPI`。
- 验证：`xcodebuild test -project "OpenCodeClient.xcodeproj" -scheme "OpenCodeClient" -destination 'platform=iOS Simulator,name=iPhone 16,OS=18.4'` 通过。

### 2026-06-18 — Message revert / Edit from here MVP

- 目标收敛为最小可用版：只做 user message 的 `Edit from here`，不做 restore dock、`unrevert` UI 或 part-level revert。
- 数据协议：`Session` 增加 `revert` 解码；`APIClient` 新增 `POST /session/:id/revert`，按当前 server 返回 `Session` 处理。
- UI：user message 的 `⋯` 菜单新增 `Edit from here`；busy session 下禁用，避免 server busy 状态下 revert 失败。
- 状态流：点击后调用 `AppState.editFromMessage`，成功后把原 user text parts 写回 composer draft，upsert returned session，并刷新 messages / diff / file status。
- 渲染语义：`ChatTabView` 使用 `AppState.visibleMessages`，当 `currentSession.revert.messageID` 存在时隐藏 `message.id >= revert.messageID` 的历史行，与 Web 的 rewind 视图保持一致。
- 测试：新增 `sessionDecodingWithRevert`、`visibleMessagesHidesRowsAtAndAfterRevertMessageID`、`editFromMessageCallsRevertAndStoresDraft`、`editFromMessageKeepsDraftUnchangedOnFailure`。
- 验证：`xcodebuild test -project "OpenCodeClient.xcodeproj" -scheme "OpenCodeClient" -destination 'platform=iOS Simulator,name=iPhone 16,OS=18.4'` 通过。

### 2026-06-14 — Markdown Web Preview 真机验收与收口

- **Phase 0/1/2 全部完成并上线**（详见前面的 Markdown Web Preview 段落）；`xcodebuild test` 全量串行通过（291 + 11 新增 = 302 passed，无回归）。
- **默认预览模式改为 Web**（PRD §5.1 / RFC §8.2 同步更新）。
- **真机 dark 模式验收暴露的 chip 对比度问题**：`<style>` 卡片用硬编码浅色背景在 dark 下糊掉；shell 给 dark 语义变量改用饱和主色（`--ok-bg=#10b981` 等，像 GitHub 暗色 issue label）；chip 用复合选择器 `.vx-chip.ok` 而非裸 `.ok` 避免被卡片 `color:var(--fg)` 覆盖。
- **切文件 WebView 残留旧内容**：根因 SwiftUI 复用同一 `FileContentView` 实例时 `.onAppear` 只触发一次；修法是 `.onChange(of: filePath)` 主动 reset content + reload（试过 `.id(filePath)` 但代价是整个 view 重建，不优雅，已 revert）。
- **新增回归测试**：`semantic_chips.md` fixture + `testSemanticChipsDarkVisible / Light` UI 测试，sentinel 文本断言守护"dark chip 糊掉"和"裸 `.ok` 被覆盖"两个真实 bug。
- **internal-writing skill 大幅升级**：
  - "CSS 颜色用主题变量 + fallback"（替代之前模糊的"主题安全"）
  - "语义类必须用复合选择器"（dogfood 抓到的特异性坑）
  - "**真正指标是新概念引入速率而非字数**"（low cognitive burden 的根本框架）
  - "状态卡当百科条目写"被列为反模式，明确卡片/表格/`<details>` 的边界
- **文档合并**：`Markdown_Web_Preview_PRD.md` / `Markdown_Web_Preview_RFC.md` 的最终决策状态合并进主 PRD §4.3.5 / 主 RFC §7.5（用 visual 表格 + `<details>` 形式，本身就是 dogfood）。两份子文档保留在磁盘但 `git rm --cached` 移除跟踪并加进 `.gitignore`，决策过程在此 WORKING.md（归档落位时间见 2026-09-13 条目）。

### 2026-06-20 — Ollama Cloud GLM 5.2 model preset

- 模型列表中将 `Ollama Kimi K2.6`（`ollama-cloud/kimi-k2.6`）替换为 `Ollama GLM 5.2`（`ollama-cloud/glm-5.2`）。OpenCode server 的 `ollama-cloud` provider registry 已通过 `scripts/regen_models_local.py` 的 `INJECTIONS` 注入 `glm-5.2` 条目（见 `opencode-official/skills/update_models.md`），model key 是 `glm-5.2`。
- `ModelPreset.shortName` 从 `Ollama Kimi K2.6 -> Kimi` 改为 `Ollama GLM 5.2 -> OGLM-5.2`（加 O 前缀和版本号，与顶部 `GLM-5.2` preset 的 shortName 区分），保持窄屏 model chip 简短。
- `canonicalModelPresetID` 新增 `ollama-cloud/kimi-k2.6 -> ollama-cloud/glm-5.2`，让之前选中 Kimi 的 session 平滑迁移到新 preset 而非掉回默认。

### 2026-06-10 — Ollama Cloud Kimi model preset

- 模型列表中将 `MiniMax M3`（`ollama-cloud/minimax-m3`）替换为 `Ollama Kimi K2.6`（`ollama-cloud/kimi-k2.6`）。OpenCode server 的 `ollama-cloud` provider registry 暴露的 model key 是 `kimi-k2.6`；直接传 Ollama library tag `kimi-k2.6:cloud` 会让 `prompt_async` 返回 204 但后台不生成 assistant message。
- `ModelPreset.shortName` 新增 `Ollama Kimi K2.6 -> Kimi`，保持窄屏 model chip 简短。

### 2026-06-08 — F3 voice rail composer

- Chat composer 从“输入框内附属麦克风”收敛为 `voice rail + text review field`：voice rail 承载录音 transport、真实 waveform、转写等待、stop-wait、preserved-audio retry；文本框承载转写审阅、修正、fallback 打字和固定 send。
- agent running 降为 composer 附近的 quiet status row，`Interrupt agent` 放入 `⋯` 菜单，避免低频破坏性动作抢过语音 steer 主路径。
- 录音中 waveform 使用 `VoiceFlowMicrophone.audioLevel` 的真实 mic level；每次开始新录音前重建 `VoiceFlowMicrophone`，避免第二次录音后 audioLevel stream 不再产出。
- 转写等待保留主动出口 `Stop transcription wait`，调用 abort-preserving-audio；preserved-audio 状态下左侧图标按钮负责 `Retry this segment`，右侧轻量动作负责 `Discard audio`，避免两个 retry 入口并给 retry 失败后的状态一个明确出口。
- 语音转写和 preserved-audio retry 的 partial transcript 写入 text review field 时自动滚到末尾，让用户能持续看到最新转写文字；普通手动输入和草稿恢复不强制滚动。
- 新增 `UITEST_F3_TRANSCRIBING_FIXTURE` / `UITEST_F3_RETRY_FIXTURE` 与对应 UI tests，覆盖 transcribing + agent running、preserved-audio retry 两个关键状态。

### 2026-06-08 — Chat history load-more diagnostics

- 对照 Android 后修复 iOS message part `files` 解码兼容性：旧历史中可能出现 `files: ["path"]` 或缺少 `additions/deletions` 的对象，Android 已兼容，iOS 之前要求完整对象，扩大 message limit 后可能静默丢掉旧记录。
- `loadMessages` / `loadOlderMessagesForCurrentSession` 增加 limit、返回条数、是否增加历史和 fallback decoder dropped record 日志，便于复现“下拉结束但历史没增加”的问题。
- 新增回归测试覆盖 `files` 字符串形态，以及 load older 从 20 扩到 40 后应用更大 message window。
- 进一步从真机日志确认：chat history limit 已从 20 扩到 40/60，但 message 请求被取消；同时 session list 的底部 `onAppear` 自动分页在 archived-heavy 数据下从 6500 连续加载到 8000。将 session list 的自动 sentinel 改为显式“Load more sessions”按钮，避免折叠 archived 区域触发无限分页并抢占 chat history 请求。
- 第二轮日志确认 session 自动分页已停止，但 SSE `session.updated` 仍高频重复替换同一 busy session，并伴随 SwiftUI “Modifying state during view update” warning。`Session` / `SessionStatus` 改为 `Equatable`，跳过 no-op upsert/status writes；`loadOlderMessagesForCurrentSession` 将实际 `loadMessages()` 放进 unstructured main-actor task，避免 `.refreshable` 取消直接取消历史消息网络请求。
- 第三轮真机日志验证：`requestedLimit=40/60` 后分别返回 `returned=40/60`，历史消息数量从 20 增加到 40/60。补充 regression test 覆盖 identical `session.updated` payload 不触发 session list 变更。

### 2026-05-30 — Speech abort/retry

- VoiceFlowKit pin 更新到 merged revision `dbbe297ea52e3a3438d227a54001b23c138c47b7`。
- Chat composer 左侧新增辅助按钮：录音/转写中显示 stop，调用 `abortPreservingAudio()` 立即释放 UI；保留音频后显示 retry，调用 `transcribe(preservedAudio:)` 重识别上一段 PCM。
- `cancel()` 语义保持不变，只有显式 abort 路径保留音频；发送按钮仍通过 `isRecording/isTranscribing/isRetryingSpeech` 门控避免并发写入 input。

## 默认工作流约定

### "用最新的 code 编译" 的默认语义

在这个项目里，这句话默认**不是**指直接拿远端最新代码原地编译。

默认含义是：

1. 进入 `adhoc_jobs/opencode_ios_client/opencode-official`
2. `fetch origin`，获取最新 `origin/dev`
3. 在**保留当前本地提交**的前提下，把当前本地集成分支 rebase 到最新 `origin/dev` 之上
4. 用 rebase 后的 server 代码继续编译、测试、部署 iOS client / server 联调环境

这条约定的目标是固定一种工作语义：**最新代码 = 最新上游 `origin/dev` + 当前本地补丁栈**。

这里的“本地提交”专指：当前分支上**已经提交**、但还没有集成到最新 `origin/dev` 之上的那些提交；**不包含** working tree 里的未提交改动。

只有当需求明确说明“不要本地提交，只编译纯上游最新代码”时，才跳过 rebase，直接基于干净的 `origin/dev` 工作。

### 为什么这样约定

- `opencode-official` 当前可验证的主线是 `dev` / `origin/dev`，不是 `master`
- 本地通常会有一组尚未上游化的 patch；直接编译纯上游会丢掉这些行为差异
- 先 rebase 再编译，能更早暴露上游变更与本地 patch 的冲突，而不是把问题留到更后面

### 执行边界

- 这是一个**保留本地提交**的集成工作流，不是“强制重置到远端”
- 如果 rebase 出现冲突或失败，默认先暂停并确认处理方式，不继续进入编译/部署阶段
- 如果只是做只读调研、API 对照或回归定位，不默认触发这条工作流

### Success criteria

- 成功标准不只是“编译产出了 binary”，还包括**运行路径正确**
- 在 `knowledge_working` 下启动 OpenCode 时，所执行的必须是这次 workflow 产出的最新 binary，而不是之前遗留在磁盘上的旧 binary
- 对当前工作流来说，只有当下面这类命令实际启动的是刚刚 rebase + build 得到的 binary，才算完成闭环验证：

```bash
OPENCODE_DB_PATH="$HOME/.local/share/opencode/opencode.db" \
OPENCODE_SERVER_PASSWORD="restart_Web@" \
/Users/grapeot/co/knowledge_working/adhoc_jobs/opencode_ios_client/opencode-official/packages/opencode/dist/opencode-darwin-arm64/bin/opencode web --hostname 0.0.0.0
```

- 如果该命令仍然指向旧构建产物，或无法证明它对应的是本轮 rebase 后的新 binary，则这次“用最新的 code 编译”不能算完成

### 运行验证边界

- 如果用户当前正在活跃使用 OpenCode，尤其已经有一个 `4096` 端口上的 server 在服务中，**不要**为了验证新 binary 去 kill、restart、或接管这个 live process
- 这种场景下，默认跳过会干扰现有使用的 runtime 验证步骤
- 如果仍然需要运行时验证，应使用单独的临时进程/临时端口完成，并且只管理自己新启动的那条验证进程，不触碰用户现有的 `4096` 进程

## 进行中

无。Markdown Web Preview Phase 0/1/2 已交付，记录见下方「已完成」。

### Markdown Web Preview（2026-06-14 启动，已交付）

> 设计见 `docs/archive/2026-06_markdown_web_preview_prd.md` / `docs/archive/2026-06_markdown_web_preview_rfc.md`。本轮交付 Phase 0/1/2。
> 决策：图片走 data URI 复用 `MarkdownImageResolver`；Web 非默认模式；编排见 RFC §12.5。
> 编译/测试约束：`xcodebuild build` 与 `xcodebuild test` 必须串行（共享 `build.db`）。
> 关键文件：`OpenCodeClient/OpenCodeClient/Views/FileContentView.swift`（mode 切换）、`Utils/MarkdownImageResolver.swift`（data URI 复用）。

**并行预备（sub-agent，主 agent 验收后并入）** ✅
- [x] 依赖调研 + 前端 shell：markdown-it 14.2.0 + DOMPurify 3.4.10（CDN-free，npm 取 dist 后拷出），shell 在 jsdom 里 5 项检查全过
- [x] fixture 生成：§9.1 九个 `.md` + `images/chart.png`(6.8KB 真 PNG) + `images/diagram.svg`，large_markdown 70KB > 60KB 阈值，安全 fixture 含 4 个 payload + sentinel

**Phase 0 — Spike（串行，主 agent）** ✅
- [x] 新增 `MarkdownWebPreviewView.swift`（`UIViewRepresentable` 包 `WKWebView`）
- [x] bundle `preview.html/css/js` + markdown-it + purify；**坑：同步文件夹会拍平子目录**，vendor 与 html 同级、src 去 `vendor/` 前缀；`loadFileURL(allowingReadAccessTo: bundleDir)`
- [x] `window.renderMarkdown(payload)` 入口，Swift 用 JSONSerialization 经 `evaluateJavaScript` 注入（不拼字符串）
- [x] WebView 内完成 渲染 + DOMPurify + 基础 CSS + 深浅色
- [x] 用 `html_cards.md` / `dark_theme_cards.md` 模拟器手工验收：卡片成形、暗色无深底深字
- [x] `xcodebuild build` 通过

**Phase 1 — Files MVP（串行，主 agent）** ✅
- [x] `FileContentView` 的 `showPreview: Bool` 改 `MarkdownPreviewMode` enum（`native` / `web` / `source`）
- [x] toolbar 二态按钮改 Picker Menu：`Native Preview` / `Web Preview` / `Markdown Source`
- [x] `contentView(text:)` 按 mode 分派；保留大文件保护（native 超阈值回 source；web 超阈值 oversize gate 先确认）
- [x] `MarkdownWebPreviewContainer` 复用 `MarkdownImageResolver.resolveImages(...)` 生成 data-URI markdown 再传 WebView
- [x] 加载中 / 渲染失败 / oversize 三态 + 一键回 Native/Source 按钮
- [x] WebView 根节点(`markdown-web-preview-webview`) + mode menu(`markdown-preview-mode-menu`) 加 accessibility identifier
- [x] 手工验收（模拟器截图存 outputs/web_preview_screenshots/）：HTML card / 暗色 / inline SVG / wide table / 安全过滤 通过
- [x] `xcodebuild build` 通过
- [x] UITEST_WEB_PREVIEW_FIXTURE + MarkdownWebPreviewUITests（5 test 全过，含安全 sentinel 断言）

**Phase 2 — 安全与 polish（串行，主 agent）** ✅
- [x] DOMPurify allowlist 禁 `script`/`iframe`/`form`/`object`/`embed`/`on*`/`javascript:`（shell 配置 + malicious_script fixture UI 断言 sentinel 渲染、script 不执行）
- [x] `WKNavigationDelegate` 拦截非 file/fragment navigation + 外链 onOpenExternalURL；workspace 相对链接经 resolveRelativeReference 解析后落 fileToOpenInFilesTab
- [x] WebView 用 non-persistent data store
- [x] 主题：input 含 colorScheme，updateUIView 按 input diff 重渲染，不重建 WebView（容器读 @Environment(\.colorScheme)）
- [x] UI tests：mode 切换 web↔source↔native 往返（UITEST_WEB_PREVIEW_MODE_FIXTURE）
- [x] unit tests：8 个图片/链接路径预处理（同目录 / 子目录 / ./ / `../` / 深层 / workspace absolute / 外部 / nil mdPath）
- [x] `xcodebuild build` + `xcodebuild test` 串行通过（291 passed，无回归）

**本轮交付完成（Phase 0/1/2）**：Web Preview 可在 Files 手动切换使用，HTML 卡片/暗色/
inline SVG/wide table/安全过滤/相对链接全部验证。截图存 `outputs/web_preview_screenshots/`。
未做（留后续）：Phase 3 `.html` artifact / Mermaid / 代码高亮 / 图片点击预览；
真机（非 simulator）验收；自定义 URL scheme 大图优化（开放问题 1 的后续路线）。
已知 fixture 细节：html_cards 的 per-status 颜色未完全还原（卡片成形但配色偏中性），
非阻塞，后续可调 fixture CSS 选择器或 DOMPurify style 处理。

- [x] **PR 合并** — design-redesign / Web Preview 已在 master
- [x] **Model 列表** — 不再维护写死 preset 表；改走 PR #149 shortlist

## 已完成（近期）

- [x] **Composer send/stop 逻辑回归修复（2026-05-29）**：
  - [x] 根因：Quiet Tech composer 重做时把 primary action 写成 `if state.isBusy { stop } else { send }`，导致 AI 运行时 send 按钮被 stop 替换，用户必须先终止才能发新消息——破坏了"一个发送 + 一个终止、运行中也能直接发"的既定产品行为（WORKING 早有记录："恢复 AI 工作中仍可发送消息：send 始终可见，stop/abort 同时显示"）
  - [x] 修复：send 按钮**始终渲染**（`canSendNow` 不含 busy 判断，busy 时只要有文字即可发），stop 改为 busy 时**额外**出现的按钮，而非替换 send；二者**上下排列**（send 在上、stop 在下，VStack），不左右并排
  - [x] 文档：design.md composer 段原本就把错误行为写成"send 原位替换为 stop"，已改正为"send 始终保留、stop 额外并存、上下排列"——根源是设计稿描述与产品行为矛盾
  - [x] 验证：iPhone build 通过
  - **分支**：`fix-composer-send-while-busy`（off master）

- [x] **Quiet Tech 视觉设计语言落地（2026-05-29）**：
  - [x] 背景：`docs/design.md` 锁定的 "Quiet Tech 冷静科技感" 设计稿（PR #62）落进 SwiftUI 代码，逐屏在模拟器截图对照 `docs/design_images/` 四张 mockup 迭代到一致
  - [x] `DesignTokens`：Brand 主色 → 电蓝 `#3B82F6`，gold 仅留给"AI 工作中"；surface/composer 灌入设计稿深色值。token **名称不变**，所有 View 继续引用，避免大面积改动
  - [x] 卡片三态语言：信息卡（tool）中性 surface 底，但**图标/工具名/文件路径/chevron 用电蓝**作为"可点"暗示（卡身中性、accent 只点在可交互元素上）；操作卡（permission）左 3pt 蓝条 + 纯文字按钮（去掉绿/蓝/红三色实底按钮）；patch 卡去橙 → 单一蓝 accent
  - [x] 消息区：用户消息保留 3pt 蓝左条 + muted 底（去掉上方 divider，靠间距分隔）；AI 回复无容器
  - [x] Composer：收成单 pill，mic 移入框内左（无描边），send 实底蓝圆角方块贴右（busy 时 stop 替换）
  - [x] Toolbar：朴素 glyph 取代填充圆；模型选择器从实底蓝胶囊 → 描边 chip
  - [x] Session 行：选中态左蓝条 baked 进圆角选中背景并 clip 在圆角内，不再戳出/与展开 chevron 打架
  - [x] Settings：Theme 改分段控件
  - [x] iPad：三栏默认全展开（`columnVisibility = .all`）；sidebar 的 file tree 默认收起为 disclosure，sidebar 主要作 session picker
  - [x] iPhone tool/patch 卡片两列 grid（信息密度），iPad 三列
  - [x] Bug 修复：重启恢复 session 时补加载消息（`loadSessions` 之前只设 `currentSessionID`，`selectSession` 因 id 已匹配而短路不拉消息，导致重启落在上次 session 显示空白历史，需手动切走再切回）
  - [x] 验证：iPhone 16 Pro + iPad Pro 11" build 干净；连本地 server 真实数据截图对照 Chat（空态 + tool/patch/permission 卡片）/ Settings / iPad 三栏
  - **PR**: #63 — feat(design): implement the "Quiet Tech" visual language

- [x] **Realtime speech WebSocket recovery V2（2026-05-25）**：
  - [x] 产品语义：长录音期间 WebSocket 断开时不中断录音，客户端用本地 PCM cache 恢复，而不是等 Stop 后才失败
  - [x] 技术方案：每个 PCM chunk 同时写入临时 `.pcm` 文件和 live WebSocket；heartbeat / send failure 触发新 session，从 cache offset 0 replay 到当前文件末尾，追上后继续 live 发送；Stop 时等待恢复完成再 commit/stop
  - [x] 约束：第一版接受每次断线都从头 replay，十分钟 PCM16 mono 24kHz 约 30MB，优先保证可靠性，性能问题后续再优化 checkpoint
  - [x] 启动体验优化：点击麦克风后立即开始 `AVAudioEngine` 录音并写入本地 PCM cache；AI Builder session POST 在后台完成，session ready 后 replay 启动期间缓存的 PCM，避免首包网络等待导致录音按钮半透明但未采集。

- [x] **Voiceflow-style 单 app target 迁移起步（2026-05-02）**：
  - [x] 对照 `adhoc_jobs/brainwave_mobile/brainwave_ios` 的 Voiceflow 配置，确认它不是独立 visionOS app target，而是主 app target 同时支持 `iphoneos iphonesimulator xros xrsimulator`，`TARGETED_DEVICE_FAMILY = "1,2,7"`，并保持同一个 bundle id
  - [x] 将 `OpenCodeClient` 主 target 改为支持 iPhone / iPad / Apple Vision：新增 `SUPPORTED_PLATFORMS = "iphoneos iphonesimulator xros xrsimulator"`、`TARGETED_DEVICE_FAMILY = "1,2,7"`、`XROS_DEPLOYMENT_TARGET = 26.0`、`SUPPORTS_XR_DESIGNED_FOR_IPHONE_IPAD = NO`
  - [x] 起初将 `OpenCodeClientVisionAssets.xcassets` 接入主 target resources，使主 target 的 visionOS build 能复用现有 layered app icon；验证通过后继续收敛到主 asset catalog
  - [x] `Citadel` / SSH tunnel 依赖保留在主 target，但通过 build phase `platformFilters = (ios, )` 限制为 iOS-only，避免 native visionOS build 继续拉起 `swift-nio-ssh`；visionOS 运行时仍走现有 `#if os(visionOS)` stub，Settings 中隐藏 SSH Tunnel
  - [x] 验证：`xcodebuild -showdestinations -project "OpenCodeClient.xcodeproj" -scheme "OpenCodeClient"` 已显示 native `platform:visionOS` / `platform:visionOS Simulator` destinations；`xcodebuild build -project "OpenCodeClient.xcodeproj" -scheme "OpenCodeClient" -destination 'platform=visionOS Simulator,id=FBB8C85C-5EC8-40CC-B2CF-DAEC86BA530B' CODE_SIGNING_ALLOWED=NO` 通过；`xcodebuild test -project "OpenCodeClient.xcodeproj" -scheme "OpenCodeClient" -destination 'platform=iOS Simulator,id=302F88CA-C2D3-4DC0-8E12-B3ED82D5A3C8' CODE_SIGNING_ALLOWED=NO` 通过

- [x] **旧 `OpenCodeClientVision` target 删除（2026-05-02）**：
  - [x] 删除独立 `OpenCodeClientVision` app target、product、build phases、build settings 和 shared scheme，项目只保留 `OpenCodeClient` 一个 app target
  - [x] 删除独立 `OpenCodeClientVisionAssets.xcassets`，将 `AppIcon.solidimagestack` 移入主 `OpenCodeClient/Assets.xcassets`，让 iOS flat icon 和 visionOS layered icon 都归属于同一个 app target 的 asset catalog
  - [x] README 构建说明改为单一 `OpenCodeClient` scheme：iPhone、iPad、Apple Vision Pro 都从同一个 scheme 和 bundle identifier 分发

- [x] **Speech recognition 失败时保留 partial transcript（2026-05-02）**：
  - [x] 根因：`ChatTabView.toggleRecording()` 在 transcription catch 路径中把 `inputText` 回滚到录音前的 `prefix`；当 AI Builders realtime WebSocket 已经流式返回 partial transcript 后再报错时，用户已经看到的文本会被覆盖掉，空 prefix 场景表现为输入框被清空
  - [x] 修复：新增线程安全的 `SpeechPartialTranscriptBuffer`，partial callback 每次同步记录最后一版 transcript；失败时使用 `prefix + lastPartialTranscript` 恢复输入框，没有 partial 时保持原 prefix 行为
  - [x] 测试：新增 `speechFailureInputPreservesLastPartialTranscript()` 与 `speechFailureInputFallsBackToPrefixWithoutPartialTranscript()`，覆盖失败恢复和无 partial fallback
  - [x] 验证：`xcodebuild test -project "OpenCodeClient.xcodeproj" -scheme "OpenCodeClient" -destination 'platform=iOS Simulator,id=302F88CA-C2D3-4DC0-8E12-B3ED82D5A3C8' CODE_SIGNING_ALLOWED=NO` 通过；`xcodebuild build -project "OpenCodeClient.xcodeproj" -scheme "OpenCodeClientVision" -destination 'platform=visionOS Simulator,id=FBB8C85C-5EC8-40CC-B2CF-DAEC86BA530B' CODE_SIGNING_ALLOWED=NO` 通过

- [x] **visionOS layered app icon（2026-05-01）**：
  - [x] 基于现有 `OpenCodeClient/Assets.xcassets/AppIcon.appiconset/AppIcon.png` 生成 visionOS 三层 icon：background / middle / foreground
  - [x] 最终采用程序按原图颜色分层，而不是直接采用模型输出透明层；这样 composite preview 与原图逐像素一致，避免透明背景被模型画成棋盘格、或绿幕抠图留下彩边
  - [x] 新增 `OpenCodeClientVisionAssets.xcassets/AppIcon.solidimagestack`，并只加入 `OpenCodeClientVision` target 的 Resources；共享 `OpenCodeClient/Assets.xcassets` 继续只保留 iOS `AppIcon`
  - [x] visionOS app icon catalog 使用 Xcode 生成的 `.solidimagestack` / `.solidimagestacklayer` 结构；每层 `Content.imageset` 使用 `idiom: vision`、`scale: 2x`，并指向 1024×1024 PNG
  - [x] `OpenCodeClient` 与 `OpenCodeClientVision` target 都使用 `ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon`；由于两个 target 引用不同 asset catalog，iOS 使用 flat `AppIcon.appiconset`，visionOS 使用 `AppIcon.solidimagestack`
  - [x] 验证：`OpenCodeClient` iphonesimulator build 通过；`OpenCodeClientVision` xrsimulator build 通过；`assetutil --info` 确认编译后的 `Assets.car` 里存在 `SolidImageStack`，名字为 `AppIcon`，三层分别为 Back / Middle / Front

- [x] **visionOS 输入区交互尺寸与窗口默认大小（2026-05-01）**：
  - [x] 录音按钮 active 状态改为红色 icon + 红色 tint 背景/描边，避免 visionOS glass/material compositing 把原来的纯红背景洗成白色
  - [x] composer 右侧 mic / send / stop 三个 action buttons 在 visionOS 上从 32pt 放大到 48pt，并把垂直间距放宽到 12pt，降低 gaze interaction 难度；iPhone/iPad 保持原 32pt 尺寸
  - [x] stop 按钮在 AI busy 时改为与录音 active 态一致的红色 icon + tint 背景/描边，而不是纯红实心背景；这样在 visionOS glass/material 下更容易保持红色语义
  - [x] composer 底部容器 padding 改为 design token：visionOS 使用 32pt horizontal / 20pt vertical，iPhone/iPad 保持 16pt / 10pt，避免右下角按钮贴近 Apple Vision Pro window resize handle
  - [x] composer 输入框高度改为跨平台 token：visionOS 48–160pt，iPhone/iPad 32–100pt，避免大窗口里输入区仍按手机高度限制
  - [x] tool-call header 右侧 open-file 图标在 visionOS 上放大为 44pt hit target + `title3` icon，方便用眼控/手势打开 patch/edit 详情文件；iPhone/iPad 保持 24pt 紧凑尺寸
  - [x] visionOS split view 左侧 Workspace / Sessions sidebar 宽度调到 iPad 默认的 130%（`1.3 / 6.0`），最小宽度同步从 10% 提到 13%
  - [x] `OpenCodeClientVision` 默认窗口尺寸设为 2304×1080，约为系统默认宽度的 180%、高度的 150%，减少首次打开后手动拉大窗口的需求
  - [x] 后续根据实机观感把默认窗口调窄并略增高：宽度从 2304 降到 1382（约 60%），高度从 1080 增到 1188（约 110%）；再把宽度微调到 1500，高度保持 1188
  - [x] 后续继续把默认窗口宽度调到 2000，高度保持 1188
  - [x] 验证：`OpenCodeClientVision` xrsimulator build 通过；`OpenCodeClient` iphonesimulator build 通过

- [x] **visionOS 原生 target 基线（2026-04-30）**：
  - [x] 新增 `OpenCodeClientVision` application target，SDK 指向 `xros`，device family 设为 Vision，源码复用现有 `OpenCodeClient/` synchronized root group
  - [x] 保留 iPad 三栏 `NavigationSplitView` 作为 visionOS 的主 layout；不引入 tab-based 顶层导航
  - [x] visionOS 首版不支持 SSH tunnel：`Settings` 中隐藏 SSH Tunnel section，启动/前后台恢复流程不再尝试自动连接 tunnel；底层 `SSHTunnelManager` 在 visionOS 使用 stub，避免链接 Citadel / swift-nio-ssh
  - [x] visionOS 首版先用系统 `AttributedString(markdown:)` 验证 target 能独立编译；后续已切换到本地 patched MarkdownUI / NetworkImage
  - [x] 兼容 visionOS API：将 `scrollDismissesKeyboard(.immediately)` 包装为平台条件修饰符，visionOS 下跳过该 unavailable modifier
  - [x] 验证：`xcodebuild -project "OpenCodeClient.xcodeproj" -target "OpenCodeClientVision" -configuration Debug -sdk xrsimulator CODE_SIGNING_ALLOWED=NO build` 通过
  - [x] 后续验证：本地 patched MarkdownUI / NetworkImage 已能让 visionOS target 直接使用 `MarkdownUI.Markdown`

- [x] **MarkdownUI / NetworkImage visionOS package patch（2026-05-01）**：
  - [x] 最初新增 `third_party/swift-markdown-ui`（2.4.1）和 `third_party/NetworkImage`（6.0.1）本地 package source，用 Xcode local package reference 替代远端 MarkdownUI reference
  - [x] 后续迁移到 GitHub forks：`grapeot/swift-markdown-ui` tag `2.4.1-visionos.1` 和 `grapeot/NetworkImage` tag `6.0.1-visionos.1`，Xcode project 使用 exact version 引用，不再 vendor `third_party/`
  - [x] `swift-markdown-ui/Package.swift` 升到 Swift tools 5.9，声明 `.visionOS(.v1)`，并把 `NetworkImage` 指向 `https://github.com/grapeot/NetworkImage` exact `6.0.1-visionos.1`
  - [x] `NetworkImage/Package.swift` 升到 Swift tools 5.9，声明 `.visionOS(.v1)`；`NetworkImage.swift` 增加 visionOS availability，并用 1x1 transparent `CGImage` 作为空图占位，避开 UIKit/AppKit-only empty image initializer
  - [x] `MessageRowView` 与 `FileContentView` 在 visionOS 上恢复使用 `MarkdownUI.Markdown`，删除临时 native Markdown fallback
  - [x] 打开 visionOS Markdown embedded image 支持：`OpenCodeClientVision` 显式链接 `NetworkImage`，`FileContentView` 与 `MessageRowView` 在 visionOS 上复用 iOS 的 `WorkspaceMarkdownImageProvider` / `MarkdownImageResolver` 路径
  - [x] visionOS 上点击 Markdown embedded image 时改为打开独立 Image Preview window；iPhone/iPad 继续使用原有 sheet 预览
  - [x] 验证：`xcodebuild -project "OpenCodeClient.xcodeproj" -scheme "OpenCodeClientVision" -configuration Debug -sdk xrsimulator CODE_SIGNING_ALLOWED=NO build` 通过
  - [x] 验证：`xcodebuild -project "OpenCodeClient.xcodeproj" -scheme "OpenCodeClient" -configuration Debug -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build` 通过
  - [x] 后续验证：打开 visionOS Markdown image gate 后，`OpenCodeClientVision` xrsimulator build 与 `OpenCodeClient` iphonesimulator build 均通过

- [x] **默认模型切换到 GPT-5.5（2026-04-28）**：
  - [x] 默认发送模型从 DeepSeek 切换为 `openai/gpt-5.5`
  - [x] GPT 预设显示名和 model ID 从 `GPT-5.4` / `gpt-5.4` 升级为 `GPT-5.5` / `gpt-5.5`
  - [x] 为已保存旧 `openai/gpt-5.4` 选择的 session 增加兼容映射，避免模型 selector 回退
  - [x] 新增默认选择与旧 GPT 选择迁移测试

- [x] **Markdown 报告图片渲染修复（2026-04-15）**：
  - [x] 根因确认：Android 能显示报告内图片，不是 markdown 内容问题；Android 会先把相对图片路径解析成 `data:` URI 再渲染，而 iOS 聊天视图原来只做了路径解析，没有把能渲染 `data:` URL 的 image provider 接上
  - [x] `MessageRowView`：为聊天中的 `ResolvedMarkdownView` 补上 `WorkspaceMarkdownImageProvider`，让已经被 `MarkdownImageResolver` 转换好的 `data:` URI 真正显示出来
  - [x] `WorkspaceMarkdownImageProvider`：增加 `workspaceDirectory` 参与路径相对化，避免 markdown 图片在文件预览里带着绝对 workspace 前缀走错 `/file/content` API path
  - [x] `FileContentView`：将 `state.currentSession?.directory` 传入 `MarkdownPreviewView` / `WorkspaceMarkdownImageProvider`，让文件预览与聊天视图在 workspace 路径语义上保持一致
  - [x] 测试修正：`WorkspaceMarkdownImageProviderTests.decodesBase64DataURL()` 改为使用真实 1x1 PNG 的 base64，而不是无效的 `"hello"` payload；新增 absolute-workspace prefix stripping 覆盖
  - [x] 验证：`xcodebuild -project "OpenCodeClient.xcodeproj" -scheme "OpenCodeClient" -destination 'platform=iOS Simulator,name=iPhone 16,OS=18.4' build` 通过；同目标 `test` 通过
  - **Commit**: `5554fe9` — fix: render markdown report images on ios
  - **Commit**: `45044d4` — test: align markdown image provider data-url coverage

- [x] **Markdown caption 图片块预览修复（2026-05-03）**：
  - [x] 根因确认：`![image](url)` 后紧跟 caption 且中间没有空行时，MarkdownUI 会把图片解析为 paragraph 内的 inline image，绕过 `WorkspaceMarkdownImageProvider`，导致远程大图按原始尺寸显示且无法点击预览。
  - [x] `MarkdownPreviewView` 渲染前将“单独一行图片 + 下一行非空文本”规范化为 image block，不改原始文件内容；真正的行内图片保持不变。
  - [x] `WorkspaceMarkdownImageProvider` 为远程 HTTP(S) 图片增加 URLSession 直接下载路径，避免远程图片依赖 OpenCode server 的 base64 文件接口。
  - [x] 新增 normalizer 测试与 HTTP(S) URL 路径测试；验证 `xcodebuild test` 通过。

- [x] **视觉重设计 Phase 2 — Mic 按钮 + 色彩统一 + 交互修复（2026-04-01）**：
  - [x] Mic 按钮移至发送按钮上方 VStack，添加圆角描边（1.5pt brand blue）使其可识别为可点击按钮
  - [x] Brand primary 从深蓝 `(0.15, 0.25, 0.55)` 改为系统蓝 `(0.0, 0.478, 1.0)`，与 iOS accent 统一
  - [x] 全局 7 处 `.accentColor` 替换为 `DesignColors.Brand.primary`（ChatToolbarView 4 处、SessionListView 1 处、ContextUsageView 1 处、ToolPartView 1 处）
  - [x] Transcribing 状态恢复可见（`surfaceLight`/`surfaceDark` 背景替代 `Color.clear`）
  - [x] 恢复 AI 工作中仍可发送消息（send 按钮始终可见，stop/abort 在下方同时显示）
  - **Commit**: `122f29c` — fix: mic button to right side with border, unify brand color to system blue
  - **Commit**: `4bf2e12` — fix: restore transcribing visual feedback and send-while-busy

- [x] **Design Token 测试覆盖（2026-04-01）**：
  - [x] 新增 `DesignTokensTests`（9 个测试）：spacing 精确值 + 单调递增、corner radii 正向排序、brand primary/gold RGB 范围、opacity 合法范围 + 暗色 > 亮色、animation slots 存在性、semantic 色互不相同
  - [x] 所有测试通过，`xcodebuild test` green

- [x] **视觉重设计 Phase 1（2026-04-01）**：
  - [x] `docs/design.md` — 11 个改进方向的完整设计文档
  - [x] `DesignTokens.swift` — 集中设计系统（Brand 主色深蓝+金黄、语义色、暖灰中性色、七档排版、间距、圆角、动画预设、阴影）
  - [x] 17 个视图文件重设计：MessageRowView、ChatTabView、ChatToolbarView、ToolPartView、PatchPartView、PermissionCardView、QuestionCardView、SessionListView、ContextUsageView、StreamingReasoningView、TodoListInlineView、FileTreeView、FileContentView、SettingsTabView、SplitSidebarView、ContentView、L10n
  - [x] 消息方向 B（无气泡 + 4pt 左侧色条），AI 消息纯文字无容器
  - [x] Composer 重设计（mic 内嵌左侧、send/stop 右侧方形按钮、输入框无描边）
  - [x] Toolbar model+agent 合并为配置 sheet，Rename 降为 .secondary
  - [x] 卡片语言统一：信息卡片去描边、操作卡片左侧色条
  - [x] Context ring 缩小 18pt + ≥85% 脉冲动画
  - [x] 所有新增 L10n key（configureTitle/Model/Agent/NoAgents）含中英翻译
  - [x] Gemini subagent 误操作修复（PathNormalizer、APIConstants/StorageKeys 恢复、hardcoded strings）
  - **Commit**: `b6ed2ac` — feat: redesign visual design system — design tokens, card language, composer, toolbar
  - **尚未实现的进阶项**（P1: session 摘要预览、子 session 连接线、session 切换淡入淡出、permission 滑入动画、消息出现动画；P2: tool 卡片 spring 展开、Logo 空状态呼吸动画、深色 Logo 资源）

- [x] **避免 session 切换时在 view update 内同步改状态（2026-03-30）**：
  - [x] 将 `ChatTabView` 中响应 `currentSessionID` 变化的草稿同步与滚动状态重置改为 `Task { @MainActor in }`
  - [x] 降低运行时 `Modifying state during view update` 告警概率，不改变现有 session 切换行为

- [x] **GLM-5-turbo 预设切换到 GLM-5.1（2026-05-03）**：
  - [x] 将模型预设显示名从 `GLM-5-turbo` 更新为 `GLM-5.1`，modelID 从 `glm-5-turbo` 更新为 `glm-5.1`
  - [x] `canonicalModelPresetID` 遗留迁移：`glm-5-turbo` 和 `glm-5.1` 均映射到新的 `glm-5.1`
  - [x] 同步更新 PRD、RFC 文档中的模型引用

- [x] **GLM-5.1 预设切回 GLM-5-turbo（2026-03-30）**：
  - [x] 将模型预设显示名从 `GLM-5.1` 更新为 `GLM-5-turbo`
  - [x] 将底层 model ID 从 `glm-5.1` 更新为 `glm-5-turbo`
  - [x] 为已保存旧 `glm-5.1` 选择的 session 增加兼容映射，避免 selector 回退到其他模型

- [x] **Chat Composer 视觉紧凑化与 Return 键行为调整（2026-03-28）**：
  - [x] 视觉：将 composer 最小高度从 44pt 继续压至 32pt，并将输入框容器/底部栏的垂直 padding 收紧到 5pt/6pt，使输入区高度更接近右侧圆形按钮，不再浪费底部空间
  - [x] 行为：修改 `ChatComposerTextView` 使 Return 键（含外接键盘 Enter）始终插入换行而非发送，并将键盘 Return 键类型从 `.send` 改回 `.default`
  - [x] 安全：保留 IME marked text 组合态安全，确保输入法确认操作不触发非预期行为；发送仅通过右侧圆形箭头按钮触发
  - [x] 测试/文档：更新 `ChatComposerKeyAction` 单元测试以匹配新行为，并同步更新 README 关于 iPad 键盘行为的说明

- [x] **iPad 中文输入法 + 物理键盘 Enter/Shift+Enter 提前发送修复（2026-03-28）**：
  - [x] 根因：Chat composer 使用 `TextField(axis: .vertical)` 的 `.onSubmit`，并额外挂了发送按钮的 `.keyboardShortcut(.return)`；在 iPad 外接键盘场景下，这两条 Return 路径会在中文输入法仍处于 marked text/composition 时抢先触发发送
  - [x] 修复：将 chat 输入框替换为一个局部 `UITextView` bridge，在 delegate 中按 `markedTextRange` 区分 IME 组合态；普通 `Enter` 发送，`Shift+Enter` 插入换行，并移除裸 `Return` keyboard shortcut
  - [x] 测试/文档：新增 composer key decision 单测，更新 chat 输入框 UI smoke 为 `chat-input` accessibility identifier，并在 README 记录 iPad 外接键盘的 Enter/Shift+Enter 语义

- [x] **iPad 新建 session 后 sidebar 重复 entry 修复（2026-03-28）**：
  - [x] 根因：`createSession()` / `forkSession()` 的 optimistic `sessions.insert(..., at: 0)` 与 SSE `session.updated` 的写入路径都能把同一个 `session.id` 再塞进本地 `sessions`；iPad sidebar 常驻可见，所以重复 row 和双 selected 会立刻暴露；切到别的 session 后 `refreshSessions()` 用服务端 canonical 列表整体覆盖，本地重复随之消失
  - [x] 修复：在 `AppState` 增加按 `session.id` 去重的 `upsertSession()` helper，并统一用于 `createSession()`、`forkSession()`、`session.updated`，确保本地 session 状态始终满足单 ID 唯一
  - [x] 测试：新增 create/fork duplicate collapse 回归测试，以及 `session.updated` 收敛重复 session 的状态流测试；验证 `xcodebuild build -project "OpenCodeClient.xcodeproj" -scheme "OpenCodeClient" -destination 'generic/platform=iOS Simulator'` 与 `xcodebuild test -project "OpenCodeClient.xcodeproj" -scheme "OpenCodeClient" -destination 'platform=iOS Simulator,name=iPhone 16,OS=18.4'` 全部通过

- [x] **GLM-5-Turbo 预设切换到 GLM-5.1（2026-03-27）**：
  - [x] 将模型预设显示名从 `GLM-5-Turbo` 更新为 `GLM-5.1`
  - [x] 将底层 model ID 从 `glm-5-turbo` 更新为 `glm-5.1`

- [x] **GLM-5 预设切换到 GLM-5-Turbo（2026-03-20）**：
  - [x] 将模型预设显示名从 `GLM-5` 更新为 `GLM-5-Turbo`
  - [x] 将底层 model ID 从 `glm-5` 更新为 `glm-5-turbo`

- [x] **默认模型切换到 GPT-5.4（2026-03-19）**：
  - [x] 默认发送模型从 `zai-coding-plan/glm-5` 切换为 `openai/gpt-5.4`
  - [x] 新会话和未保存过模型选择的默认发送路径直接落到 GPT-5.4

- [x] **oh-my-opencode 默认 agent 与 Gemini model ID 修正（2026-03-17）**：
  - [x] 全局 `oh-my-opencode.json` 默认 agent 从 GLM-5 切换为 sisyphus ultraworker（Claude Opus 4.6）
  - [x] Gemini model ID 修正：`google/gemini-3-flash` -> `google/gemini-3-flash-preview`，`google/gemini-3-pro` -> `google/gemini-3.1-pro-preview`

- [x] **iPhone 左缘右滑打开 Session List（2026-03-19）**：
  - [x] 实现：`ChatTabView` 左侧新增窄透明 edge target，仅 compact width 启用；从左边缘向右拖拽满足阈值时走与 toolbar 相同的 `showSessionList = true`
  - [x] 约束：要求起点贴左边缘、横向位移足够、纵向漂移有限，避免把普通纵向滚动误判成打开 session list
  - [x] 测试：新增 `SessionListEdgeSwipeBehaviorTests`，覆盖合法左缘右滑、非左缘起手、以及过度纵向拖拽三种情况

- [x] **Model selection 切换 session 后显示错误模型修复（2026-03-14）**：
  - [x] 根因：`inferAndStoreModelForCurrentSessionIfMissing()` 有 `guard selectedModelIDBySessionID[sessionID] == nil` 前置条件，当 persistence 有旧值时直接跳过推断，导致 `selectedModelIndex` 保留上一个 session 的值
  - [x] 修复：重命名为 `syncModelFromMessageHistory()`，移除 persistence 非空即跳过的 guard，每次加载完 messages 后都从消息历史推断实际模型并更新选择；`applySavedModelForCurrentSession()` 保留为同步快速路径

- [x] **Context ring 常驻可见 + AI 处理中保持数值（2026-03-14）**：
  - [x] 根因 1：`ChatTabView` 在 `state.isBusy` 时向 `.navigationBarTrailing` 注入 `ProgressView`，视觉上遮盖 ring → 删除该 ProgressView block
  - [x] 根因 2：AI 处理中服务器创建新 assistant 消息带 `tokens: {total: 0}`，旧过滤 `tokens != nil` 命中该空消息导致 ring 显示 0% → 改为 `tokens != nil && tokens.total > 0`，跳过空 token 消息
  - [x] 缓存机制：`AppState._cachedContextUsage`（`@ObservationIgnored`）缓存最后一次有效 snapshot；messages 加载中/provider config 缺失时返回缓存值（同 session 限定）；切换 session 时清缓存

- [x] **语音转写 partial transcript 实时展示（2026-03-11）**：
  - [x] AIBuildersAudioClient：`transcribe` 新增可选 `onPartialTranscript` 回调，`streamPCMOverRealtimeWebSocket` 收到 `transcript_delta` 时累积并回调
  - [x] AppState.transcribeAudio：透传 onPartialTranscript
  - [x] ChatTabView：转写过程中将 partial 实时写入输入框，完成后用 final 替换；失败时恢复 prefix

- [x] **Markdown 大文件/长行崩溃修复（2026-03-11）**：
  - [x] 根因：MarkdownUI 对超长单行（如 transcript 段落 3000+ 字符）或大文件会 freeze/crash（GH #426、#396）
  - [x] 修复：FileContentView 在渲染前检测 `maxLineLength > 1500` 或 `totalLength > 60KB`，满足时直接用 RawTextView 跳过 MarkdownUI
  - [x] MarkdownPreviewView 内保留二次 fallback；loadContent 与 onAppear 保留调试日志

- [x] **Realtime Speech 语音转写修复（2026-03-11）**：
  - [x] 根因 1：API URL 构造错误——`URL(string: "/v1/...", relativeTo: base)` 会替换 base 的 path，导致 `https://space.ai-builders.com/backend` 请求到 `/v1/...` 而非 `/backend/v1/...`
  - [x] 修复：`buildAPIURL` 确保 base path 以 `/` 结尾，使相对路径正确追加；session 创建、testConnection 均改用该 helper
  - [x] 根因 2：m4a 转 PCM 失败——`AVAudioConverter` 对 AAC/m4a 有已知问题，抛出 `nilError`
  - [x] 修复：改用 `ExtAudioFile` API 读取并转换，直接输出 24kHz 16-bit mono PCM
  - [x] 新增 `buildAPIURLPreservesMountPath`、`buildAPIURLWithoutMountPath` 单元测试
  - [x] 增加 SpeechProfile 调试日志（session POST url、ws_url、websocket connect、各步骤失败详情）

- [x] **Session 树状层级视图（2026-03-03）**：
  - [x] 背景：agent 派出 background sub-agent 时会创建子 session（`Session.parentID` 指向父 session），此前所有 session 平级显示导致列表 cluttered
  - [x] 实现：`SessionNode` 树结构 + `AppState.buildSessionTree(from:)` 静态方法，按 `parentID` 递归构建层级；孤儿 session（parentID 指向不存在的 session）自动提升为根节点
  - [x] UI：子 session 缩进（depth × 24pt）、字号缩小（`.subheadline`）、颜色变淡（`.secondary`）；父 session 左侧显示 chevron 折叠/展开按钮
  - [x] `expandedSessionIDs: Set<String>` 跟踪展开状态（默认收起），`toggleSessionExpanded()` 切换
  - [x] iPhone（`SessionListView`）和 iPad（`SplitSidebarView.SessionsSidebarList`）同步更新为树状递归渲染
  - [x] 单元测试：7 个测试覆盖层级构建、孤儿处理、排序、多级嵌套、空输入、归档过滤、折叠状态切换

- [x] **Session 创建仅限 Server default（2026-02-25）**：
  - [x] 根因：`POST /session` 不支持传 directory，新 session 始终落在 server 的 current project；iOS Project 选择器只过滤列表，不改变创建目标
  - [x] 实现：仅 Server default 时提供创建按钮；选具体 project 时新建按钮置灰 + info 图标提示去服务器端切换
  - [x] `canCreateSession`、`chatCreateDisabledHint`；ChatToolbarView、SessionListView 置灰 + info
  - [x] 文档：lessons §16、RFC §4.3.1、PRD §4.4.3
- [x] **Project 选择功能（2026-02-25 完成）**：
  - [x] PRD/RFC 更新：添加 Project (Workspace) 设计
  - [x] 实现 `Project` 数据模型、`APIClient.projects()`、`sessions(directory:limit:)`
  - [x] 更新 `AppState`：projects、selectedProjectWorktree、customProjectPath、effectiveProjectDirectory
  - [x] Settings UI：Project Picker（Server default / 项目列表 / Custom path）
  - [x] 单元测试：Project 解码、effectiveProjectDirectory 逻辑；修复 SessionDeletionSelectionTests.makeSession 缺 archived 参数
  - [x] 解决「手机端只能看两周前 sessions」根因：Web 与 iOS 默认看的 project 不同，现支持按 project 过滤
- [x] **Agent 选择功能（2026-02-21 完成）**：
  - [x] RFC/PRD 更新：添加 Agent 数据模型、API、UI 设计（v0.2 / RFC-002）
  - [x] 实现 `AgentInfo` 数据模型（含 mode 过滤：primary/all 显示，subagent 隐藏）
  - [x] 实现 `APIClient.agents()` 方法
  - [x] 更新 `AppState`：添加 agents 列表（prefill 5 个默认 agent）、selectedAgentIndex、loadAgents()
  - [x] 更新模型列表：GLM-5（默认）/ Opus 4.6 / Sonnet 4.6 / GPT-5.3 Codex / GPT-5.2 / Gemini 3.1 Pro / Gemini 3 Flash
  - [x] 更新 `ChatToolbarView`：chip 横向滚动改为下拉列表（Model + Agent）
  - [x] 更新 `promptAsync`：传递选中的 agent
  - [x] 单元测试：Agent API 解码 + mode 过滤测试
  - [x] OpenCode-Builder 设为默认 agent
- [x] **渲染性能优化 1/3（行级去全局状态订阅）**：`MessageRowView/ToolPartView/PatchPartView` 移除 `@Bindable AppState` 直连，改为最小必要数据 + 文件打开回调，降低长会话下无关状态变更触发的整页重算
- [x] **渲染性能优化 2/3（Scroll Anchor 轻量化）**：`scrollAnchor` 从“全量拼接所有 message/streaming 字符串”改为基于 `messageCount + lastMessageSignature + streaming chars` 的 O(1)/小常量签名，避免长会话下每次状态变化都全量遍历
- [x] **渲染性能优化 3/3（Markdown 快速路径）**：对纯文本消息走 `Text` 渲染，仅在检测到 Markdown 语法特征时使用 `MarkdownUI`，降低长会话中大量普通文本消息的解析与布局开销
- [x] **消息分段加载（3 轮对话）**：默认仅拉取最近 3 轮（6 条）message，聊天页顶部显示“下拉加载更多历史消息”，每次下拉再扩展 3 轮并重新拉取
- [x] **SSH Tunnel 远程访问**（Citadel 集成完成）：
  - [x] SSHKeyManager：Ed25519 密钥生成/存储（Keychain）/公钥显示
  - [x] SSHTunnelManager：连接/断开/状态
  - [x] SSHTunnelConfig 数据模型
  - [x] Settings UI：SSH Tunnel 配置区域
  - [x] AppState 集成：SSH 连接状态
  - [x] 单元测试
  - [x] 添加 Citadel 依赖（SPM）
  - [x] 实现实际 SSH 连接逻辑（本地 127.0.0.1:4096 → SSH DirectTCPIP → VPS 127.0.0.1:remotePort）
  - [x] 修复 project deployment target（避免 UITests 无法在 simulator 上运行）
- [x] **UI 改进**（低优先级）：busy 状态用菊花代替圆形按钮
- [x] **权限请求交互修复**：支持 Allow once / Allow always / Reject，并确保 POST `/session/:id/permissions/:permissionID` 带 body `{"response":...}`
- [x] **SSH Public Key UI**：未连接时也应可生成/查看/复制公钥（避免 sheet 内按钮全灰）
- [x] **Permission 卡片位置**：permission 对话卡片应渲染在消息流底部（默认滚动到最底可见），并位于 activity/thinking 行的上方
- [x] **Activity 计时持久化**：计时从消息 `time.created/time.completed` 推导，避免重启 app/切换 session 后从 0 重置
- [x] **Activity/Busy 状态抖动**：session.status 轮询结果不覆盖近期 SSE；activity 文案更新做 2.5s debounce + debug log
- [x] **Per-turn Activity 行**：每个 user turn 的末尾保留 completed activity 行（显示耗时）；当前 in-progress turn 在底部显示 running activity 行
- [x] **iPhone 发热明显热点修复（滚动）**：移除 running activity 每秒计时对 `scrollAnchor` 的影响，避免每秒触发 `scrollTo("bottom")` 动画
- [x] **全量 Code Review 文档重写（2026-02-13）**：删除并重写 `docs/code_review.md`，聚焦架构/性能/安全的明显问题与优先级
- [x] **SSH TOFU 安全基线**：替换 `acceptAnything`，首次连接信任 host key，后续强校验并支持重置信任主机
- [x] **SSE 主通道收敛**：移除 busy 常驻轮询，改为 SSE 重连后一次性 bootstrap 同步（messages + permissions）
- [x] **AppState 重构（PermissionController）**：权限事件解析/回写与 pending 映射从 AppState 抽离，补行为测试
- [x] **AppState 重构（Iteration C - ActivityTracker）**：activity 状态推导/防抖/时长规则抽离，补行为测试
- [x] **Activity Row 提前 completed 修复**：当 session.status 变 idle 但仍有 running/pending tool 或 streaming 时保持 running，不提前停表
- [x] **SSH UX 完整化**：Settings 增加「Copy Public Key」、setup guide 与灰字提示（启用 SSH 后需点上方 Test Connection）
- [x] **Session 快速切换竞态修复（全量拉取）**：对 `loadMessages/loadSessionDiff` 增加 requestedSessionID 校验，丢弃过期响应，避免 A→B→A 后被旧 B 结果覆盖
- [x] **Activity Row 提前 completed（二次）修复**：`running/completed` 判定改为“当前 turn + busy 状态优先”，不再依赖 `completedAt == nil`，避免仍在运行时误显示 completed
- [x] **SSH UX 修复**：默认 Server Address 改为 `127.0.0.1:4096`；开启 SSH 后配置变更自动重连；View Public Key 在 enabled 场景不再空白；`Set Server Address` CTA 改为显式蓝色按钮
- [x] **Settings 关闭按钮一致性**：sheet 右上角改为英文 `Close`，避免英文界面出现中文“关闭”
- [x] **Localization 规划**：新增 `docs/features/localization/research.md`（原 `docs/dev_localization.md`），给出 en/zh-Hans 双语落地路线与分批迁移计划
- [x] **SSH 前后台自动恢复修复**：进入后台时主动断开 SSH/SSE；回前台恢复时若健康检查失败，强制重建一次 SSH tunnel 再 refresh
- [x] **SSE 重连状态补偿**：SSE bootstrap 与 `server.connected` 事件时补拉 `/session/status`，避免仅补消息不补状态
- [x] **Busy 卡死/Abort 无效感修复**：poll 合并时对“缺失于 poll 结果但本地仍 busy/retry”的会话降级为 idle，并同步清理 streaming；abort 后立即补拉状态+消息
- [x] **Todo 渲染兼容性修复（OpenCode 升级）**：兼容 `TodoItem` 新旧字段（`status/priority/id` 与 legacy `completed`），并修复 tool state `metadata.todos`/`output(JSON)` 解析；`metadata.input` 非字符串时不再导致 todo 卡片空白
- [x] **SSH runtime crash 防护（NIO channel state）**：修复 `SSHTunnelManager` 中跨线程调用 channel/context close 的并发问题（统一切回 NIO eventLoop 执行），避免 `Sent channel window adjust on channel in invalid state` 触发 fatal
- [x] **SSH Public Key 交互补强（二次）**：`View Public Key` 改为始终走 `generateOrGetPublicKey()`（不再优先读可能为空的缓存值），并将 `Copy Public Key` + `View Public Key` 合并为同一行按钮，减少 Settings 区域占用
- [x] **Tailscale / Server Address UX（2026-03-01）**：ATS 例外为 `ts.net` 添加 `NSIncludesSubdomains`；`correctMalformedServerURL` 修正 `host://host:port` 畸形格式；`ensureServerURLHasScheme` 无 http/https 时自动补 `http://`；修正时机改为 lose focus（`@FocusState` + `onChange`），避免每字符改写；Server Address 键盘 `submitLabel(.done)` 显示 Done

## 已完成

- [x] Session 列表：Chat Tab 左侧列表按钮，展示 workspace 下所有 Session，支持切换、新建、下拉刷新
- [x] PRD 更新（async API、默认 server、移除大 session/推送/多项目）
- [x] RFC 更新（MarkdownUI、原生能力、Phase 4 暂不实现）
- [x] Git 初始化、.gitignore（含 opencode-official）、docs 移至 docs/
- [x] 初始 commit：docs、OpenCodeClient 脚手架
- [x] Phase 1 基础：Models、APIClient、SSEClient、AppState
- [x] Phase 1 UI：Chat Tab、Settings Tab、Files Tab（占位）
- [x] Phase 1 完善：SSE 事件解析、流式更新、Part.state 兼容、Markdown 渲染、工具调用全行显示
- [x] Phase 2：Part 渲染（reasoning 折叠、step 分隔线、patch 卡片）、权限手动批准、主题切换
- [x] UX 简化：一行 toolbar（左：新建/重命名/查看 session；右：3 模型图标），移除 Compact、Import、Model Presets
- [x] Phase 3：文件树（递归展开、按需加载）、文件内容（代码行号、Markdown Preview 切换）、Files Tab（仅 File Tree）+ 文件搜索
- [x] Tool/Patch 点击跳转：write/edit/apply_patch 等含 path 的 tool，点击可「在 File Tree 中打开」文件预览（path 来自 metadata、state.input.path/file_path/filePath、patchText 解析）
- [x] apply_patch path 解析修复：patchText 以 "*** Begin Patch\n*** Add File: " 开头，改用 range(of:) 查找
- [x] Tool 卡片增加「在 File Tree 中打开」按钮（label 旁文件夹图标）+ context menu
- [x] Markdown 预览：使用 MarkdownUI 库（swift-markdown-ui 2.4.1）替代自定义渲染，完整支持 GFM（表格、标题、代码块、列表等）
- [x] 单元测试：defaultServerAddress、sessionDecoding、messageDecoding、sseEvent、partDecoding
- [x] UI 打磨：放大输入框（3-8 行，capsule 形状）、模型选择器胶囊渐变、渲染风格 SF Symbols、消息气泡优化、工具/补丁/权限卡片圆角柔化、MarkdownUI 用于 chat 消息渲染
- [x] Chat：AI response 支持文字选择/复制（含 Markdown 渲染）
- [x] Chat → 文件跳转：改用 URLComponents 编码 query，统一规范化 file path；补充空内容 warning log
- [x] Tool 卡片：理由/标题收起态最多两行 + 省略号，展开态显示完整 Reason
- [x] Session Todo（task list）：支持 `/session/:id/todo` 拉取 + SSE `todo.updated` 更新；`todowrite` tool 卡片内渲染 todo（方案 B，不做顶部常驻）
- [x] Phase 3：Think Streaming delta
- [x] Phase 3：iPad / Vision Pro 布局：`horizontalSizeClass == .regular` 时左右分栏（左 Files、右 Chat），Settings 为 toolbar 按钮
- [x] iPad / Vision Pro 布局升级：三栏（NavigationSplitView）— 左 Workspace（Files+Sessions）/ 中 Preview / 右 Chat
- [x] iPad 三栏列宽比例：Workspace ≈ 1/6；Preview ≈ 5/12；Chat ≈ 5/12
- [x] iPad 三栏可拖动：设置默认 ideal 宽度，但允许用户拖动分隔条调整
- [x] iPad 文件预览内联：左侧选择文件或 Chat tool/patch 点击文件时，更新中间 Preview（不再弹 sheet）
- [x] iPad Preview 刷新按钮：中间栏右上角提供手动刷新（重新加载文件内容）
- [x] 测试覆盖：SSE 事件结构、session 过滤、PathNormalizer、路径规范化
- [x] iPad 消息流密度优化：tool/patch/permission 卡片在 iPad 三列网格横向填充；text part 仍整行显示
- [x] PathNormalizer 加固：percent-encoding 解码、file:// 兼容、最基本的 ../ 防御、绝对路径 → workspace 相对路径解析（修复 tool read 预览空内容类问题）
- [x] 文档同步：PRD/RFC 补充 iPad 三列网格说明；lessons.md 增加“PRD/RFC→code→test→build/test”的工作流
- [x] Code review 已归档
- [x] 语音输入（AI Builder Speech Recognition）：录音（mic 权限）→ 调用 `/v1/audio/transcriptions` → 文本追加到输入框
- [x] iPad 外接键盘：回车发送（submitLabel/send + keyboardShortcut Return）
- [x] 网络安全边界：WAN 禁止 http://（强制 https://）；Settings 展示 scheme 与提示
- [x] 3.1 apply_patch 显示为 "patch"（ToolPartView.toolDisplayName）
- [x] 3.2 Settings HTTP 时 scheme 橙色 + info 图标
- [x] 1.1 AppState 详细规划
- [x] Bug: tool layout — thinking 并入最后一条 MessageRowView，不另起行打断网格
- [x] Bug: Diff/文件预览 — 横向滚动、minWidth 填满、textSelection
- [x] Bug: Markdown 源码视图宽度 — Markdown/Preview 切换后源码视图只占左半边导致提前换行（改用 RawTextView 让文本充满可用宽度）
- [x] Todo 2.4 按方案 B 暂不强调
- [x] 最近 commit/push：9b4b842（tool layout、Diff 预览、Settings HTTP info、1.1 规划、2.4）
- [x] **GLM-4.7 → GLM5**：模型更新为 `zai-coding-plan` / `glm-5`
- [x] **新增模型**：增加 `openai` / `gpt-5.3-codex-spark`（GPT-5.3 Codex Spark）
- [x] **iPhone 模型短名**：iPhone 顶栏模型 chip 显示 `GPT` / `Spark` / `Opus` / `GLM`，iPad 显示全称
- [x] **Tool 卡片颜色区分**：`todowrite` 使用绿色强调，其它 tool 使用主题色（accentColor），便于快速扫读
- [x] **Patch 卡片样式对齐**：与 tool 卡片一致的淡底色 + 细描边，信息更清晰
- [x] **卡片视觉一致性**：tool/patch/permission/user message 统一淡底色透明度（0.07）+ 细描边（0.14）风格
- [x] **Session title 自动更新**：监听 SSE `session.updated` 事件 + 发送后轮询刷新，无需手动重命名
- [x] **Thinking 打字机效果修复**：收到 `message.part.updated`（reasoning）时固定在消息列表底部显示 `StreamingReasoningView`，不再依赖 messages 已有 reasoning part
- [x] **录音前校验 AI Builder Token**：token 为空 / 正在测试 / 测试未通过时弹窗提示先去 Settings 配置
- [x] **Test Connection 转圈状态**：Settings AI Builder 连接测试时显示 "Testing..." + ProgressView
- [x] **AI Builder 测试状态可持久化**：Test Connection 成功后，OK 状态跨 App 重启保持；仅在 token/baseURL 变更时自动失效
- [x] **发送/录音按钮上下并排**：iPhone/iPad 均改为 VStack 布局，send 在上、mic 在下、abort（如有）在最下
- [x] **Session 列表按更新时间排序**：使用 `sortedSessions` 按 `time.updated` 降序排列
- [x] **Session 行时间显示按更新时间**：Session 列表的“xx 分钟前”改为 `time.updated`
- [x] **Session 列表去蓝色**：列表文本使用中性色（灰），当前 Session 用背景高亮
- [x] **Session 操作按钮顺序调整**：Chat 顶部 toolbar 左侧按钮顺序改为 Session 列表 → 重命名 → Compact → 新建 Session
- [x] **切换 Session 空白 bug 修复**：切换时先清空 messages/parts/streaming 状态再加载新 session 数据
- [x] **服务端错误信息展示**：assistant message 带 `error.data.message` 时在消息中以红色卡片显示
- [x] **iPad 侧边栏上下分区**：左侧改为上 Files（File Tree）下 Sessions（列表点击切换右侧 Chat Session）
- [x] **Workspace 左栏等高**：iPad Workspace 左栏 Files/Sessions 两块高度 1:1
- [x] **iPad Workspace 文件预览内联**：在 Workspace 左侧 File Tree 点文件，更新中间 Preview 栏
- [x] **todowrite 仅渲染 todo**：Tool 卡片不再显示 todowrite 的 raw JSON input/output，只保留渲染后的 todo 列表
- [x] **Context usage ring**：Chat 顶部模型与齿轮之间新增上下文占用环，点击弹出 token/cost 明细（无数据时灰色空环）
- [x] **Context provider config 加载修复**：`GET /config/providers` 解码兼容 array/dict 变体；点击 ring 时若未加载则自动触发加载，并在失败时显示错误信息
- [x] **Context sheet 默认大小优化**：iPad 打开即为 large（避免先小后逐步变大）
- [x] **输入草稿持久化**：按 sessionID 持久化未发送输入，切换 session 可恢复；发送成功后清空
- [x] **模型选择按 Session 记忆**：切换 session 时自动恢复该 session 上次选择的模型（避免全局覆盖）
- [x] **发送重复消息修复**：busy/polling 场景下去重 optimistic temp user message，避免 UI 显示两条
- [x] **Busy/Retry 会话轮询增强**：将 `retry` 与 `busy` 同等视为 busy；busy 时自动轮询刷新，退出 busy 自动停止
- [x] **Chat Activity 消息**：将“当前操作 + 耗时”渲染为消息流中的最后一条（按 session 记忆）；运行中每秒更新，结束后定格为 Completed 并保留到下一次运行；文案参考 web：reasoning 以 `**title**` 提取为 `Thinking - title`，tool 以类型映射到 “Searching/Making edits/Running…”
- [x] **loadMessages 解码兜底**：支持空 body/非数组 payload（`messages`/`data`/`result` 包裹、单对象）以避免轮询因解析失败中断
- [x] **Streaming 期间消息可见性**：轮询合并保留临时 user 消息与 streaming assistant draft（避免 busy 空列表时 UI 闪回/丢失）
- [x] **Chat 空状态优化**：无 session / busy(retry) / 空消息分别展示不同提示；scroll anchor 纳入 streaming delta 长度避免滚动不刷新

## 待办

- [x] **Code Review 1.1**：AppState 拆分（SessionStore/MessageStore/FileStore/TodoStore，保持对外 API 不变）
- [x] **Code Review 1.2**：SSE 调研（API 单行 data 已满足，RFC 规划，加 Accept/Cache-Control 头）
- [x] **Code Review 1.3**：SSE message.updated 按 sessionID 过滤
- [x] **Code Review 1.4**：PathNormalizer 统一路径规范化（Utils/PathNormalizer.swift）
- [ ] **Phase 4：iPad / Vision Pro 布局优化**：可考虑（可选）Preview 栏支持“固定/关闭当前文件”等更细粒度控制
- [x] **模型替换（OpenAI）**：GPT-5.2 替换为 GPT-5.3 Codex Spark（短名 `Spark`），并将 GPT-5.3 Codex 的 iPhone 短名改为 `GPT`
- [ ] **iPhone 发热排查与优化（暂缓）**：按当前优先级先暂停，后续再做 Instruments 复核与进一步优化
- [x] **Activity Row 逐 turn 保留校验（代码审查）**：已完成一轮代码级检查（逐 turn completed + 新 turn running 逻辑）；真机交互回归继续跟进
- [x] **全量 Codebase Review 文档重写**：删除旧 `docs/code_review.md` 并按当前代码重写，聚焦架构/可重构点/明显性能与安全问题
- [x] **SSE 主通道 + 一次性 bootstrap**：移除 busy 常驻轮询，保留重连/进入会话的一次全量补偿同步
- [x] **AppState Refactor Iteration B（PermissionController）**：先补测试，再抽离权限控制逻辑并保持外部接口不变

### Code Review 改进（来自 code_review.md）

- [x] **4.2 Race Condition**：Session 切换添加 `sessionLoadingID` 防止快速切换时竞态
- [x] **3.2 Error Presentation**：统一错误处理模式
- [x] **3.3 Magic Numbers**：提取常量（列宽比例、动画时长等）
- [x] **3.4 Test Coverage**：添加 AppState 层面测试
- [x] **3.5 View Decomposition**：拆分 ChatTabView
- [x] **3.1 AppState Size**（部分完成 - 已提取 Store，完整 Coordinator 待定）：继续提取 Coordinator
- [x] **4.1 Memory Leaks**：SSE 连接 deinit 处理
- [x] **4.4 Default Server**：修改默认服务器配置

## 遇到的问题

1. **Local network prohibited (iOS)**：连接 `192.168.180.128:4096` 时报错 `Local network prohibited`。需在 Info.plist 添加：
   - `NSLocalNetworkUsageDescription`：说明为何需要本地网络，首次访问会弹出权限弹窗
   - `NSAppTransportSecurity` → `NSAllowsLocalNetworking`：允许 HTTP 访问本地 IP
   - 用户需在弹窗中要点「允许」才能连接

2. **发送后卡住**：发送失败时无反馈，输入框已清空导致用户不知道失败。修复：发送失败时恢复输入、显示错误 alert、发送中显示 loading

3. **发送后无实时更新**：发送成功、web 端已有回应，但 iOS 端需重启才能看到。原因：
   - SSE 仅在 `willEnterForegroundNotification` 时连接，首次启动时未连接
   - 部分事件（如 `server.connected`）无 `directory` 字段，解析失败
   - 修复：在 `refresh()` 成功后调用 `connectSSE()`；`SSEEvent.directory` 改为可选；发送成功后启动 60 秒轮询（每 2 秒 loadMessages）作为 fallback

4. **loadMessages 解析失败**：LLM 输出 thinking delta 时，`Part.state` 期望 String 但 API 返回 object（ToolState）。报错：`Expected to decode String but found a dictionary`。修复：新增 `PartStateBridge`，支持 state 为 String 或 object，object 时提取 `status`/`title` 用于 UI 显示

5. **Unable to simultaneously satisfy constraints**：键盘相关 (TUIKeyboardContentView, UIKeyboardImpl) 的约束冲突。来自系统键盘，非应用代码，通常无需修复。

6. **术语澄清**：Think streaming 实指 Think（ReasoningPartView）的展开/收起行为，非 Tool。

7. **轮询时 messages 解析噪声**：busy/retry 期间偶发 `The data couldn’t be read because it is missing`（空 body / payload 形态不稳定）。修复：APIClient 增加空 body guard + 多形态解码兜底；AppState 捕获 DecodingError 仅记录日志，避免把 polling 当作连接失败。

8. **SSH runtime fatal（NIO channel state）**：在 Settings 页滚动等场景偶发 `Sent channel window adjust on channel in invalid state`。定位为 `SSHTunnelManager` 中从 NW 回调线程直接调用 NIO `channel.close/context.close`，导致状态机竞态；修复为统一通过 `eventLoop.execute` 调度关闭。

9. **Simulator SpringBoard 崩溃（非 App 进程）**：最新崩溃日志显示 `Process: SpringBoard`，线程 `com.apple.xpc.activity.com.apple.SplashBoard` 触发 `dispatch_assert_queue`，属于模拟器系统组件异常，不是 `OpenCodeClient` 进程崩溃。结论：与当前业务代码改动无直接因果；排查优先使用“重启/抹除 simulator + 重新安装 app”路径。

10. **View Public Key 部分场景仍空白**：在 SSH enabled 但连接失败时，旧逻辑会先读本地缓存公钥，存在命中空字符串导致 sheet 为空的风险。修复：打开 sheet 时统一通过 `generateOrGetPublicKey()` 获取并做 trim + empty guard，异常时走错误弹窗。

11. **Tailscale MagicDNS 需 ATS 例外**：公司策略要求所有 host 使用 ATS/HTTPS，但 Tailscale MagicDNS（`*.ts.net`）解析的服务器通常跑 HTTP。修复：在 Info.plist 的 `NSAppTransportSecurity` 下添加 `NSExceptionDomains` → `ts.net` → `NSExceptionAllowsInsecureHTTPLoads: true` + **`NSIncludesSubdomains: true`**（关键：无此键则 `ts.net` 不匹配子域名如 `host.example.ts.net`），仅对 Tailscale 域名豁免 HTTPS 要求；其他域名仍受 ATS 约束。**Server Address 畸形格式**：iOS `.textContentType(.URL)` 或粘贴可能产生 `host://host:port` 格式，导致请求连到 80 端口、ECONNREFUSED。修复：`correctMalformedServerURL` 修正畸形；`ensureServerURLHasScheme` 无 http/https 时补 `http://`；修正时机为 **lose focus**（`@FocusState` + `onChange`），避免每字符改写；键盘 `submitLabel(.done)` 显示 Done。

## 决策记录

（记录实现过程中的技术决策）

## API 验证（localhost:4096）

- **GET /project**：✅ 返回 `Project[]`，含 id/worktree/vcs/time
- **GET /session?directory=&limit=**：✅ 按 worktree 过滤 sessions，limit 默认 100
- **GET /global/health**：✅ `{ healthy, version }`
- **GET /config/providers**：✅ 返回 `providers: array`（非 dict），每项含 `id`, `name`, `models: { modelID: ModelInfo }`。已修复 iOS 解析。
- **GET /agent**：✅ 返回 `[AgentInfo]`，含 name/description/mode/hidden/native 字段。iOS 端过滤 mode=subagent。
- **Import from Server**：依赖 config/providers，解析修复后应可正常导入。

当前模型预设（4 个）：
| 显示名称 | providerID | modelID |
|----------|------------|---------|
| GLM-5.1 | `zai-coding-plan` | `glm-5.1` |
| GPT-5.4 | `openai` | `gpt-5.4` |
| GPT-5.3 Codex | `openai` | `gpt-5.3-codex` |
| DeepSeek | `deepseek` | `deepseek-v4-pro` |

Agent prefill（5 个，OpenCode-Builder 默认）：
- OpenCode-Builder (mode=all)
- Sisyphus (Ultraworker) (mode=primary)
- Hephaestus (Deep Agent) (mode=primary)
- Prometheus (Plan Builder) (mode=all)
- Atlas (Plan Executor) (mode=primary)

## Diff 问题

`GET /session/:id/diff` 实测返回 `[]`，即使 session 有 write 操作。GH #10920 等表明可能是 OpenCode server 端 session_diff 追踪问题，官方 web 客户端也可能遇到。暂不修复，待 server 端修复。

## 工具卡渲染重做（仅设计，未实现）

在 design.md 末尾新增 "工具卡渲染重做" 章节。**注意：最初探索过像素风，但放弃了——OpenCode 整体不做像素化**，吸引人的是那套**信息组织方式**而非像素质感。**只落设计 + 效果图，不改代码**，实现放后续 PR。

三个具体改动：
1. **区分谁说话**：用户消息保留蓝左竖条；OpenCode 回复**去头像**但加 "OpenCode" 文字标题 + **保留现有模型小字**（不动）。用不同 visual style 明确分开。
2. **文件卡 2 列网格**：patch/edit/write/read → 文件卡（file 图标 + 文件名 + chevron），2 列网格排列。
3. **合并成 "N tool calls"**：其余工具 → `▸ 3 tool calls`，展开看里面逐条。

排列：版式优先的近时间序（相邻同类聚合），不分组、不加分区标题。边界：不引入像素风、模型选择器不动、不要右上角用户头像、AI working 维持现有 gold 轻动效。

效果图见 `docs/design_images/tool_cards_chronological.png`（gpt-image-2 生成）。
