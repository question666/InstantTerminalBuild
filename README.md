# Instant Terminal Build v1.13.2（SBB 终端自动完工 + MOF 自定义选项）

## v1.13.2 · SBB

SBB 蓝图建造时，ITB 等待帕鲁终端可用，再恢复后续建筑提交。单机与房主保留快速完工，远程玩家按角色工作速度施工。默认缓冲 300 毫秒，最长等待 30 秒。

MOF 可调整同步、缓冲、超时、重试、提示和日志。原版每人最多保留 10 个待建造框架。大型蓝图建议安装 More Pending Buildings（3796036982），专用服务器需在服务端安装。

ITB pauses SBB submissions until the Palbox is ready. Hosts retain fast completion. Remote players build at their work speed. Defaults are a 300 ms buffer and a 30 s timeout.

MOF controls sync, buffer, timeout, retries, messages and logging. For more than 10 pending structures per player, install More Pending Buildings (3796036982) on the host or dedicated server.


适用 **幻兽帕鲁 1.1（Steam / Windows）**，基于 **UE4SS v4.0.0（UE4SSExperimentalPW）** 的独立**客户端** Lua 模组。

## 一句话简介
默认只自动建造 **SBB（Simple Building Blueprints）蓝图放置生成的帕鲁终端 PalBoxV2 虚影**；接入 **MOF（Mod Options Framework，目录名 `PalModOptions`）** 后，可在游戏内选项面板自定义 **手动终端是否也自动建** 与 **外部打断后续建延时**，**点「应用」立即生效**。

## v1.12.10 卡顿与无故停顿优化（StaticFindObject 路径解析 + 精确模态窗口白名单）
- **掉帧根因（实测计数）**：v1.12.1 追踪期 `FindAllOf` 调用约 **0.3 次/秒**；v1.12.6 去掉跨帧 UObject 缓存后改为每 tick 按地址重扫，v1.12.9 单追踪器实测达 **20.7 次/秒**（3 秒 62 次 `BP_BuildObject_PalBoxV2_C`/`BP_InteractableCapsule_C` 全对象表遍历），多个追踪器并发成倍放大。
- **修复 1（零热扫描且跨帧不存 UObject）**：只跨帧保存 `GetFullName()` 提取的**纯路径字符串**与**地址字符串**，每 tick 用 `StaticFindObject(path)` 解析当帧活句柄并核对 `GetAddress() == 预期地址`（与 SBB `BlueprintModeUI` 的 object handle 解析方式一致）。胶囊解析增加**当 tick 内记忆化**（同一 tick 内多次检查复用一次新鲜解析）。只有路径解析不到时才当场 `FindAllOf` 兜底，逻辑 tick 从不跳过、计时零漂移。
- **停顿根因（线上日志）**：v1.12.9 把全部 `PalUserWidgetStackableUI` 都当模态窗口，误收了建造模式普通组件（`WBP_PalBuilding_C`、`WBP_PalBuildObjectList_ForDisplay_C`、`WBP_BlueprintLibraryPanel_C`、`WBP_PalDismantling_C`），且 `StaticFindObject` 解析不了这类 `/Engine/Transient` 控件路径，5 次未命中宽限逐个轮转导致 `14:38:50–54` 停顿 **3.4 秒**、`14:38:59–14:39:04` 停顿 **4.7 秒**。
- **修复 2（精确白名单 + 共享节流核验）**：UI 让行只认指定根窗口（箱子 `WBP_ItemChest_C`/`WBP_IngameMenu_Chest*`、`WBP_Common_Inventory`、`WBP_IngameMenu_PalBox*`、`WBP_PalStorageMenu`、角色背包主窗、ESC 根菜单、设置与 MOF 选项窗口），跨回调只存 `地址 -> 类名` 字符串；窗口存在性与 `IsInViewport()` 用**全局共享、最多 4Hz 且仅在有候选窗口时执行**的 `FindAllOf("PalUserWidgetStackableUI")` 核验，关闭钩子立即移除并立即清空缓存（平时无窗口时 0 次扫描、0 误让行）。
- **顺带修复静默延时死锁边界**：若发锤后玩家立刻开箱/翻滚导致互动掉落且服务器回执丢失（`pending_reply=true` 超 900ms 宽限期），让行结束后不再被排他静默分支永久卡住，超过宽限期即释放 pending 并按自定义延时恢复。

## v1.12.9 视频版自由行动手感（移动/跳跃/蹲下/翻滚/箱子/召唤收回）+ MOF 与手动终端开关
- **视频版本定位**：用户提供的 `bandicam 2026-12-25 12-51-06-138.mp4`（46 秒）拍摄于 12:51:06–12:51:52，对应线上热重载的 **v1.12.1**（12:42:50 生效、13:00:40 被 v1.12.2 替换）。视频内 SBB 终端约第 10 秒放置，中途召唤帕鲁、多次开关箱子、移动与蹲下身位，最终在约 45 秒完成建造。
- **移动锁回归修复**：v1.12.6 将通用 `unwrap` 收窄为只解 Lua table 后，移动解锁处 `TMap:ForEach` 的键 `k` 未用 `unwrap_live_param` 解包，`value_to_string(k)` 取不到 `"action"`，导致 `MoveDisableFlag`/`JumpDisableFlag` 的 `action` 从未被清除（线上日志 `free movement while building active` 自 14:02 起零出现）。现对 ForEach 的键和值都在当帧回调内用 `unwrap_live_param` 解包，并打印一次当前 true 标记采样便于核验。
- **全程不抢玩家操作**：保留召唤/收回让行（动作实例 3.5s 窗口 + 队列 65/68）并扩展至翻滚（14 `RollingAction`、69–72/103–105/111–112 步移与动作实例名）及其他非锤动作实例（含跳跃动作 13；排除自身挥锤 26 与空闲残留 106），以及所有开启中的非 HUD `PalUserWidgetStackableUI` 窗口（箱子 `WBP_IngameMenu_Chest`/`WBP_ItemChest`、仓储、帕鲁终端菜单、建造菜单、MOF/ESC 菜单等）。跨回调只存窗口地址/路径字符串，用 `Close`/`OnPostClose` 钩子与 `StaticFindObject` + `IsInViewport()` 核验。
- **安静延时续建**：让行期间不发 `StartTriggerInteract`、不调用 `EndTriggerInteract`/`TerminateInteract`/`CancelCurrentInteract`（绝不关掉箱子 UI），让行期间顺延静默计时器，动作结束或窗口关闭后才起算 `external_resume_delay_ms`（MOF 可调 150–60000ms，默认 1200ms；最小 150ms 也不会打断长操作），随后自动续建直至 DONE。
- **保留既有成果**：v1.12.8 的 Hook 回执 `RemoteUnrealParam` 解包与 SBB 不永久拉黑自动续建、v1.12.7 的官方 MOF SDK 可选接入 + `InstantTerminalBuild.json` 镜像热加载、v1.12.4 起的手动终端安全识别开关（开启手动还会清除旧的手动放弃标记以便立即补建）均保留。

## v1.12.8 修复 SBB 终端回执误判与召唤打断后不再续建
- **根因（线上日志 + 代码实证）**：UE4SS `RegisterHook` 回调参数（`result`、`request_id`）是 `RemoteUnrealParam` **userdata** 包装器。v1.12.6 将通用 `unwrap` 收窄为只解 Lua table 后，`on_player_work_result` 中的 `tonumber(unwrap(result))` 恒为 `nil`，导致服务器返回 `result=0`（成功）也被误判为「拒绝」，3 次后写入永久放弃表 `abandoned_actors`（仅重进世界清空）。线上日志显示终端在召唤发生前约 1.5 秒就已被停掉并拉黑，后续扫描均被 `begin_tracking` 的 `abandoned_actors` 拦截。
- **修复**：回执 hook 参数在同步回调栈内用 `unwrap_live_param`（`:get()`）正确解包；遇到不可解析的回执仅忽略，不计入拒绝、不收锤。
- **恢复韧性**：SBB 白名单终端不再写入永久 `abandoned_actors`；真被拒、无进展或超时退出本轮追踪后，以及每次召唤/收回让行窗口结束时，都会按纯地址字符串延迟重新查找存活句柄并续建（不跨帧缓存 UObject）。

## v1.12.7 MOF 可选依赖与 SBB 式本地 JSON 配置
- **参考 SBB（`BlueprintResearch.modconfig.json` + `persist_mod_options_values`）的双源设置模型**：
  - 本地配置文件：`<ITB模组根目录>/InstantTerminalBuild.json`（与 `Scripts/` 目录同级，不在 `Scripts/` 内；首次启动若不存在会自动生成带说明的标准 JSON）。
  - 字段：`manual_terminal_enabled`（布尔，默认 `false`）、`external_resume_delay_ms`（整数毫秒，默认 `1200`，范围钳制 `150–60000`；本地 JSON 允许任意整数如 175，不强制步长 10）。另兼容 UTF-8 BOM、CRLF、整行 `//` 注释、尾逗号，以及 SBB 风格的 `{"live": ...}` 包裹写法；未知字段（如 `_readme`）自动忽略。
  - **没装 MOF / MOF 未启用**（未安装、mods.txt 禁用、启动 3.85s 窗口后 MOF 未就绪、SDK 缺失或注册被拒）：使用本地 JSON，并自动热加载——既在 ITB 已有的界面关闭/终端/建造事件里即时检查（0.25s 节流），也有仅在此本地模式下运行的 1 秒内容比对定时器（绝不读写任何 MOF 共享变量）。若 JSON 语法错误或字段类型不对，日志只警告一次并继续沿用上一次正确值，改对后自动恢复生效。
  - **MOF 启用时**（官方 `register_when_ready` 成功回调）：以 MOF 值为唯一生效来源（若 MOF 还没有自己的 ini 存档，先用本地 JSON 值作为官方 `initial_values` 种子迁移进 MOF；`initial_values` 已做步进 10 对齐净化以通过 MOF `normalize_schema`）。同时在启动对账与每次新的 MOF Apply 代次里，把 MOF 生效值镜像回写到本地 JSON（数值未变不写盘、不在热路径写盘），这样以后卸载或禁用 MOF 时会无缝继承最后一次 MOF 设置的值。
  - `Info.json` 的 `Dependencies` 保持 `["UE4SSExperimentalPW"]`，符合官方第 1 节 Optional framework 规范，MOF 缺失绝不阻塞 ITB 正常建造功能。

## v1.12.6 官方一次性 SDK 接入与反复点应用崩溃修复
- **崩溃修复（原生访问违例 `0x10000201b`）**：此前 `sbb_terminal_ghosts` / `manual_terminal_ghosts` / `capsule_cache` / 追踪器 `state.actor` 跨回调缓存了 `UObject` userdata；对象销毁、内存被复用后，巡检/tick 调用 `is_valid_object -> unwrap -> value:get()` 触发 UE4SS `__index("get")` 在 C++ 层读取伪 `ClassPrivate` 与 `ChildProperties` 导致硬崩溃（`pcall` 无法捕获）。v1.12.6 起：
  - 通用 `unwrap` 仅解包 Lua table（`rawget`），绝不向 `UObject` userdata 发送 `"get"` 索引；
  - 跨回调只保存纯字符串地址与布尔标记，彻底移除跨帧缓存的 `UObject` / `FProperty` 字段；
  - 每次 sweep / tracker tick / 权威重试 / 胶囊还原都从当次 `FindAllOf("BP_BuildObject_PalBoxV2_C")`（或胶囊类扫描）按地址解析当前存活的新鲜句柄，仅在本次同步调用内使用，对象消失时幂等清理。
- **MOF 官方一次性接口（对齐 `DEVELOPER_API.md` v0.1.16）**：
  - 随模组附带官方 `DeveloperSDK` 原封不动的 `PalModOptionsClient.lua` 与 `pmo_json.lua`（位于 `Scripts/`，`require("PalModOptionsClient")` 加载），启动调用 `Client.register_when_ready`（有限启动窗口，回调严格一次）；
  - 删除 ITB 自写的 50ms 常驻设置轮询和跨 Session 对端清单恢复桥：ITB 不再写任何其它模组的 `Manifest`/`Registry`（除官方 SDK 在 `Registry` 末尾追加自身 ID 外）；
  - 改为从 ITB 自有游戏/UI 事件调用 `Client.sync`：正在建造的追踪 tick（150ms）与续建重试、终端生成/状态钩子、初始 2s/6s/15s 巡检，以及 `PalUserWidgetStackableUI:Close` 界面关闭事件。建造中点应用 ≤约 0.2 秒生效；完全空闲时开启「手动终端」在关闭/返回菜单或下一个终端事件时立即开建（符合官方「禁止常驻定时器监视设置」规范）；
  - 官方边界说明：MOF 官方规定启动窗口结束后若 MOF 框架自身被重载，消费模组也需重启。`UE4SS-settings.ini` 已设 `EnableAutoReloadingLuaMods = 0`（点应用写 ini 不会再重启 MOF），故正常游戏与点应用中 Session 不变，SBB 等一次性注册模组不会从列表消失；切勿在运行中按 Ctrl+R 单独重载 MOF（若重载了 MOF，请重启游戏让所有一次性注册模组一起重新注册）。

## v1.12.5 修复 MOF 点应用后丢失 SBB 选项
- 根因：MOF 把设置保存到 `PalModOptions/Scripts/config/*.ini`，而 UE4SS `EnableAutoReloadingLuaMods = 1` 监视整个 `Scripts` 目录（含子目录），导致每次点「应用」约 0.7 秒后 UE4SS 自动重载 `PalModOptions`。MOF 重载后生成全新 Session 并把 `Registry.<新Session>` 重置为空，而 SBB / SBBPromptStudio 用的是官方一次性注册接口（无常驻轮询），不会在新 Session 重新注册，于是列表只剩有轮询的 ITB。
- ITB 侧自愈桥：当 ITB 的 50ms 轮询检测到 MOF `Session` 从旧值变为新值（MOF 自身被重载但 ITB 持续运行）时，自动从旧 Session 的 `Registry.<旧Session>` 与 `Manifest.<旧Session>.<id>` 抓取对端清单，把新 Session 中缺失的对端 Manifest 与 Registry 条目无损接回（最多持续 100 拍 / 5 秒幂等确保）。绝不覆盖新 Session 中已存在的有效 Manifest，绝不写入或改动 MOF 管理的 `Values` / `Generation`。
- 本机配套设置（已在部署时写入并备份）：将 `UE4SS-settings.ini` 的 `EnableAutoReloadingLuaMods` 设为 `0`，从根源阻止 MOF 因保存 ini 而重启（需重启游戏一次生效；Ctrl+R 手动热重载仍可用）。

## v1.12.4 稳定性修复
- 修复在 MOF 中开启「手动放置终端也自动建造」点应用后可能发生的 UE4SS 原生崩溃（访问违例）。手动扫描改为精确终端类 `BP_BuildObject_PalBoxV2_C` 加 `PersistentLevel` 真实关卡实例过滤，取消非终端对象的 `BuildObjectId`/`MapObjectModel` 属性反射探测，点应用的副作用延后到独立游戏线程定时器执行。

## v1.12.3 排版修复
- 精简 MOF 面板两项选项的说明文字（全部 ≤32 汉字当量，适配 MOF 固定 66px 行距与 32px 说明框），消除说明换行成 3 行后溢出压到下一项标题的重叠。

## v1.12.2 新功能（MOF 接入）
1. **手动放置终端也自动建造**（`manual_terminal_enabled`，布尔值，默认 `false`）
   - `false`（默认）：只建 SBB 认领的终端虚影（与 v1.12.x 一致）。
   - `true`：手动放置的终端虚影也自动建（恢复 v1.11.3 的手动终端能力）。墙/地基/屋顶等非终端构件依旧不碰。
   - **即时生效**：开启瞬间立即扫描地图上已存在的手动终端虚影并开始跟踪；关闭瞬间立即停止正在施工的手动终端跟踪器、调用 `EndTriggerInteract`/`TerminateInteract`/`CancelCurrentInteract` 释放互动并还原胶囊位置（带幂等停止标志，无残留定时器复跑）。
2. **外部打断后续建延时（毫秒）**（`external_resume_delay_ms`，整数，默认 `1200`，范围 `150–60000`，步长 `10`）
   - 控制跳跃/取消等外部原因导致敲锤互动掉出后，等待多久再自动重发原版工作请求。
   - **严格按设定值延时**：修复了 v1.12.1 中安静延时未到时落入 `pending_reply / stalled / else`（700ms 常规重试）分支、导致默认 1.2s 实际约 0.7s 就续建的隐患。
   - **召唤让行独立优先**：`BP_ActionSpawnOtomoPal` / `BP_ActionReturnOtomoPal` 实例监听（3.5s 让行窗口）与动作队列 `65/68` 门控不受此延时参数控制，即使把延时调到最小 150ms 也不会顶掉召唤/收回。

### 即时生效实现原理
- 模组在 `Scripts/main.lua` 单文件内嵌官方 `pmo_json` 编解码器（MIT 许可），通过 `ModRef` 共享变量向 MOF 发布 schema（`id = InstantTerminalBuild`，`apply_mode = "event"`），不重启模组。
- 后台每 **50ms** 读取一次 `Generation.<session>.InstantTerminalBuild`（只读一个数值，不读磁盘）；只有代际变化时才解析 `Values` JSON 并应用。
- **热重载安全**：ITB 从不覆写 MOF 的 `Values` / `Generation`；在 MOF 尚未发布 `Values` 前（例如刚启动还没打开过选项菜单），从 MOF 的 `config/InstantTerminalBuild.ini` 读取已保存设置。
- **未安装 MOF 时**：静默回退到内置默认值（仅 SBB 终端 + 1200ms 延时），功能照常工作。

## 默认触发规则（未开启手动开关时）
- 通过 `BP_SBBBuildSessionActor_C:SBB_BuildSessionObserveBuildActor` 获取 SBB 认领的 `PalBuildObject`，仅将其中帕鲁终端写入白名单。
- 手动放置的终端、其它模组终端、非终端构件默认不触发；SBB 类未加载时每 2 秒静默重试挂钩。

## 建造与让行特性（保留）
- **单机 / 主机**：补满 `CurrentWorkAmount` 并调用游戏自身 `OnFinishWorkInServer`，约 1 秒变实体。
- **专用服务器 / 非主机联机**：服务器无需安装任何模组（`bAllowClientMod=True`），走原生 `StartTriggerInteract` 交互流程，由服务器按角色工作速度推进（1000 工作量，默认速度 100 约 10 秒），真实入档。
- **自由走动跳跃**：只清除本地 `MoveDisableFlag` / `JumpDisableFlag` 中 `action` 项，从不移动角色或镜头。
- **360° 任意距离与方向**：交互胶囊贴身跟随 + 触发前写入并读回校验 `TargetInteractiveObject`。
- **远端复制中断恢复、拆虚影立即释放、拒单与无进度安全阀**全部保留。

## 安装与路径
- 工坊订阅或手动把 `InstantTerminalBuild` 目录放入 `Palworld/Mods/NativeMods/UE4SS/Mods/`，`mods.txt` 加 `InstantTerminalBuild : 1`。
- MOF（可选）：安装并启用 `PalModOptions` 后，按 ESC → **模组选项 / Mod Options** → 选择 **即时终端建造（ITB）** 修改，点 **应用**。
- 日志：`Palworld/Mods/NativeMods/UE4SS/UE4SS.log`，过滤 `[ITB]`（`MOF settings applied` 行会打印每次生效的最新参数值）。
