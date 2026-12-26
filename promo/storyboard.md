# BotLoft — 一个人的 AI 团队

**成片**：48 秒｜1080 × 1920｜30 fps｜中文竖版。全片 UI 为依据 iOS SwiftUI 布局重新绘制的示意画面，不是应用实录；聊天内容为虚构示例。暗色编辑式舞台 + Aurora 紫蓝玻璃、发光粒子、弹性侧栏、手机推拉、节奏切换。主标题位于画面纵向 10%–90% 安全区内。

## 真实依据 / 卖点

1. **个人 AI 集结**：`PlatformId` 列出 Grok Bot、ChatGPT Dot、Meta Muse、Hark 等；Hermes 为 legacy agent，不作为新增连接方式宣传（`Sources/Models/SyncProtocol.swift`）。
2. **原生 iPhone 工作台**：SwiftUI 会话卡片覆盖侧栏，侧滑露出 Agents / Rooms；无需电脑或 BotLoft 账户（`Sources/Views/RootTabView.swift`、`SidebarDrawer.swift`、`README.md`）。
3. **一个 Room，多 AI 协作**：把已连接的 Agent 放入同一会话（`Sources/Views/RoomsView.swift`、`Sources/Services/LocalRoomOrchestrator.swift`）。
4. **四种回答模式**：Parallel 同时回答、Peer review 草稿/复核/终稿、Relay 轮流接力、Commander 拆分并汇总（`RoomReplyMode`，`LocalRoomOrchestrator.swift`）。
5. **数据留在设备**：聊天和 Rooms 本地保存；Direct 凭据存在 iOS Keychain，Web 会话隔离（`README.md`）。不宣称第三方服务离线运行，也不保证 Direct 始终可用。

## 分镜 / 声音设计

| 时间 | 画面与动效 | 画面文案 | 节奏 / 声音 |
|---|---|---|---|
| 00–03 | 黑场闪现、紫蓝轨道汇聚成手机，巨型字快速推进 | 你的 AI，为什么还在各聊各的？ | 原创 120 BPM 合成鼓第一拍 + 低频冲击、反拍静音 |
| 03–09 | iPhone 侧栏弹出，多 Agent 圆形标记依次点亮，视觉对应应用 Chats 列表 | 一个工作台。所有 AI 就位。 | 四拍 kick / clap，Agent 入场时短脉冲 |
| 09–15 | 手机会话卡片滑回，示意消息上浮，输入框微呼吸 | 想问谁，随手切换。 | 琶音上行，消息出现时细碎 click |
| 15–22 | 侧栏从 Agents 转至 Rooms，多个头像向同一 Room 吸附 | 不只是聊天。让 AI 组队。 | 过门扫频 + 短鼓填充 |
| 22–29 | Room 内三条答复依次弹出，同时出现 Parallel / Peer review 四模式标签 | 并行回答，交叉复核。 | 每个答复配同音阶点音；底鼓持续 |
| 29–36 | Relay / Commander 卡片交替，连线传递再汇总 | 接力推进，拆解任务。 | 交错 hi-hat + 低频落点 |
| 36–42 | 手机缩近，标出 On-Device / Keychain；玻璃光圈包围数据点 | 原生 iPhone 工作台。数据留在设备。 | 节奏暂收，暖和弦抬升 |
| 42–48 | 手机旋回舞台，BotLoft 品牌标题定格、粒子落幕 | BotLoft / 一个人的 AI 团队 | 终止和弦 + 尾音收束，不留黑帧 |

声音为代码合成的无采样音乐与音效。UI 只出现虚构任务和回复，不含真实邮箱、电话、密钥、凭据。封面为同视觉体系的 3:4 独立版式。

## 再生成

在仓库根目录运行：`python3 promo/render.py`。需要 Python 3、Pillow、NumPy、fontTools（仅首次子集化字体时）、ffmpeg（含 libx264 / AAC）；使用 `promo/NotoSansSC-subset.ttf`（OFL 授权见 `promo/OFL.txt`）以及应用仓库内 Plus Jakarta Sans 字体。生成视频、封面及供人工核验的 8 张帧图（帧图存于 `promo/checks/`，不提交）。
