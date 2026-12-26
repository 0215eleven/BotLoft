# BotLoft — 一个人的 AI 团队

54 秒，1080 × 1920，30 fps；真实 iOS SwiftUI 页面结构的 HTML 高保真重建，内容为虚构中文示例，并非 iOS 模拟器录屏。机身内部逐屏由 Chromium 截图；实际 App 连接状态及聊天内容会因用户而异。主标题保持在上下 10% 安全区内。

## 对照依据

- `RootTabView.swift`：聊天全屏卡片，侧滑露出抽屉；抽屉顶部 Chats / Rooms 双段选择器，底部 Add Agent / New Room 与 Settings；没有底部 Tab 栏。
- `BotListView.swift`：26 pt Logo、Plus Jakarta Sans 20 pt 字标、14 pt 名称、12.5 pt 预览、40 pt 助手头像、14 pt 选中态圆角。
- `ChatView.swift`：左上 38 pt 毛玻璃抽屉按钮、胶囊型头像 + 在线状态、底部 26 pt 圆角输入框、紫蓝渐变发送箭头。
- `RoomsView.swift`：Room 标题/成员及回复模式胶囊、目标栏、群聊消息/成员头像、输入栏；四种模式取自 `SyncProtocol.swift` 的 Parallel、Review、Relay、Commander；模式选择按 `RoomInspectorSheet` 的分段控件重建。
- `ThemeStore.swift` / `PlatformBadgeView.swift`：Aurora 浅色底 #F6F7FA、深色 #0A0B0F，浅色强调 #5B63F5，深色 #8C93FF；渐层光晕及玻璃效果。
- 头像和标志均读取仓库 `Resources/Assets.xcassets/Mark*`、`Platform*`、`BotLoftLogo` 的真实资源。UI 中名称/任务/消息均为演示文本；不包含邮箱、电话号码或密钥。数据留在本机是聊天/Room 本地储存，不代表第三方 AI 离线运行。

## 分镜（120 BPM，场景切换落在拍点）

| 时间 | 视觉 | 拍点 / 音效 |
|---|---|---|
| 00–03 | 超大字直击：所有 AI 助手，一个 App 里组队干活；8 个真实 Mark 头像从四周汇聚 | 首拍冲击、轨道聚合 |
| 03–09 | Aurora 浅色抽屉列表，Grok、Dot、Muse、Hark 等头像围绕倾斜手机汇集 | 头像依次进场，kick / hi-hat |
| 09–15 | 全屏真实聊天页，问题进入，Grok 的中文回复逐字流出；手机轻微摇移 | 八分音符琶音、流式脉冲 |
| 15–21 | 抽屉切到 Rooms：产品发布计划及灵感实验室；三位助手吸附进同一 Room | 甩镜扫频、拍点转场 |
| 21–27 | Room 中 Grok → Dot → Muse 轮流接力，目标栏与输入栏始终在场 | 每一条答复配合高频敲击 |
| 27–33 | 模式页面在 Parallel / Review / Relay / Commander 间切换，每 1.5 秒一次 | 四次节奏重音 |
| 33–39 | 深色 Room，分工与复核对话再次推进 | 低频脉冲，短促上行扫频 |
| 39–45 | 两台聊天手机阵列，同时展示浅色 / 深色，镜头轻微旋转 | 和弦抬升与节拍停顿 |
| 45–50 | 设置页先深后浅，外观与本机数据展示；不宣称 AI 离线 | 氛围垫底 + 冲击 |
| 50–54 | 真 Logo 定版、BotLoft 和「一个人的 AI 团队」 | 最终低频冲击，和弦收束 |

## 重现

从仓库根目录运行 `python3 promo/capture_ui.py && python3 promo/render.py`。依赖 Python 3、Pillow、NumPy、fontTools（仅重新生成字体子集时需要）、Playwright、Google Chrome 和带 libx264 / AAC 的 ffmpeg。已提交的 `interface.html` 是基于 SwiftUI 的页面重建；`capture_ui.py` 先将浅色/深色/流式文本等每个状态输出至忽略提交的 `promo/ui-frames/`，`render.py` 用这些真实资源合成电影式镜头、程序音轨、封面、10 张关键帧，以及最终视频。音轨为无采样程序合成，包含 kick、clap、hi-hat、riser、whoosh、impact。

逐秒自审用 `ffmpeg -i promo/botloft-promo.mp4 -vf fps=1 promo/checks/seconds/%02d.png` 提取 54 帧并拼联系表；检查遮挡、空屏、错字、重复与 UI 可信度。封面为独立 1080 × 1440 PNG。

## 自审与成片参数

按秒抽取 54 帧，完整检查两轮。第一轮发现开场头像压字、Rooms 飞入头像挡列表、聊天页信息偏空、浅/深色双机互叠及原音轨峰值过高；调整头像轨迹、增加可信的历史会话、缩放双机间距、重新处理音轨后重渲，第二轮逐张检查无文字遮挡或空屏。最终成片 54 秒、1080 × 1920、30 fps、H.264 + AAC 128k、faststart，大小 3.92 MB；音频解码后 mean -14.4 dB、peak -2.3 dBFS。
