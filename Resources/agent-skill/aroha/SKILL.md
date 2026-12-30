---
name: aroha
description: 用 aroha 命令控制这台 Mac 上的 Aroha 播放器：在后台打开用户片源库或媒体服务器里的指定影片、集数和位置，暂停、跳转、倍速、音量、换集、换字幕和音轨、截图、开关弹幕和超分补帧、调整窗口、关闭播放，以及查询和订阅播放状态。用户要看某部番或电影，或要控制正在播放的内容时使用。
---

# Aroha 播放控制

## 准备

用户要先在 Aroha 的「模块」页打开「终端与 Agent 控制」，并在模块设置里拷贝安装命令，到终端执行一次。命令不能代替用户打开模块或授权。

没有安装时，可以直接调用应用里的 `Aroha.app/Contents/Helpers/aroha`。

## 规则

- 只能播放用户片源库和媒体服务器里已有的内容，不接受网址和文件路径。
- 片名对不准时会返回候选，不会播放。把候选给用户选，或者在用户说得足够清楚时用 `--id` 再试，不要猜。
- `server_unreachable` 表示有服务器没有答复，不等于没有这部内容。`stillReading` 为 `true` 表示片源库还在第一次读取，稍后再试可能就能找到。
- Aroha 没有运行时，只有 `play <片名>` 和 `play --id` 会启动它。启动和播放都在后台进行，不会切换到 Aroha。
- `sentToRoom` 为 `true` 表示用户正在一起看，命令已交给房间，对所有人生效，结果由房间决定。用 `status` 查看实际状态。
- 中途结束 `aroha play <片名>` 不会取消开播，Aroha 仍会继续打开这部影片，直到 `--timeout` 用完。

## 返回格式

每条命令输出一个 JSON，`help` 除外。

```json
{"ok":true,"result":{"sentToRoom":false}}
{"ok":false,"error":{"code":"not_playing","message":"没有正在播放的内容"}}
```

按 `code` 判断错误，`message` 是给人看的说明。以后的版本可能增加字段和错误码。

## 开播

```bash
aroha play "片名" --season 1 --episode 3 --at 12:30 --width 1280 --place center
aroha play --id "服务器/条目" --episode 3 --fullscreen on
```

| 参数 | 说明 |
|---|---|
| 片名 | 和 `--id` 二选一。要写完整，不分大小写和繁简。以 `--` 开头的片名写在 `--` 后面 |
| `--id` | 编号，来自 `search` 或候选列表 |
| `--season` | 第几季，特别篇为 `0`。不填时在正片里找，几季都有这一集时返回候选 |
| `--episode` | 第几集。剧集必填，电影不填 |
| `--at` | 开始位置，秒数或 `12:30`、`1:02:03`。不填时按应用的续播设置。一起看时，如果房间正在放这一集，所有人都会跳到这个位置；暂时不能确定房间的播放位置时返回 `not_ready` |
| `--timeout` | 最多等待的秒数，1 到 600，默认 60。超时后不会再开始播放 |
| 窗口参数 | 见[窗口](#窗口)，开始播放后生效 |

开始播放后才返回：

```json
{"ok":true,"result":{"item":{"id":"a/12","kind":"episode","title":"片名","season":1,"episode":3,"episodeTitle":"标题"},"sentToRoom":false,"window":{"fullscreen":false,"height":720,"width":1280,"x":320,"y":140}}}
```

窗口没有调整成功时仍算开播成功，原因在 `windowError`。在一起看的房间里，窗口参数不生效，也会返回 `windowError`。

出错时可能附带：

| 字段 | 出现在 | 内容 |
|---|---|---|
| `candidates` `total` | `ambiguous` `server_unreachable` | 最多 20 个候选和总数。候选有 `id` `kind` `title`，知道时有 `year`，单集还有 `season` `episode` `episodeTitle` |
| `stillReading` | `ambiguous` `server_unreachable` `not_ready` | 片源库是否还在第一次读取 |
| `servers` | `server_unreachable` | 没有答复的服务器名称。没有起名的显示为类型加序号，如 `Emby 1` |
| `item` `seasons` | `episode_required` `episode_not_found` | 找到的剧集，以及每季有哪几集：`[{"season":1,"episodes":[1,2,3]}]` |

## 查找

```bash
aroha search "片名" --limit 20
```

返回 `items`（格式同候选）、`total`、`unreachable`（没有答复的服务器）和 `stillReading`（片源库还在第一次读取，结果可能不全）。`--limit` 为 1 到 100。

## 控制

| 命令 | 作用 |
|---|---|
| `aroha play` | 继续播放 |
| `aroha pause` | 暂停 |
| `aroha toggle` | 在播放和暂停之间切换 |
| `aroha seek 12:30` | 跳到某处 |
| `aroha forward 5` `aroha back 5` | 向前或向后跳几秒，不填为 10 秒 |
| `aroha speed 1.5` | 倍速，0.25 到 4 |
| `aroha next` `aroha previous` | 下一集、上一集 |

返回 `sentToRoom`。影片还没载入时，`seek` `forward` `back` `speed` 返回 `not_ready`；影片无法播放时返回 `playback_failed`。

| 命令 | 作用 | 返回 |
|---|---|---|
| `aroha screenshot --subtitles on` | 截图，不填时按应用的设置决定要不要字幕。播放窗口被完全遮住、最小化或不在当前桌面时可能无法截图，返回 `screenshot_failed` | `file` 图片路径 |
| `aroha volume 50` `aroha volume +10` | 设置或增减音量，0 到 150。静音时调大会恢复声音 | `volume` `muted` |
| `aroha mute on` | 开关静音 | `on` |
| `aroha subtitles off` | 开关字幕。再打开时回到刚才那条。没有字幕时返回 `no_track` | `on` |
| `aroha track subtitle 2` | 换字幕或音轨（`audio`），编号见 `status` 的 `states.track`。没有这一条时返回 `no_track` | `tracks` |
| `aroha close` | 关闭正在播放的内容 | |
| `aroha danmaku on` | 开关弹幕 | `on` |
| `aroha upscaling off` | 开关超分 | `on` |
| `aroha interpolation on` | 开关补帧 | `on` |

后三个由各自的模块提供，模块没有开启时返回 `unavailable`。

## 窗口

```bash
aroha window --width 1280 --place top-right
aroha window --fullscreen on
```

| 参数 | 说明 |
|---|---|
| `--width` `--height` | 单位点。只填一个时按画面比例算出另一个。最小约 960 × 600，最大为屏幕可用区域 |
| `--x` `--y` | 窗口左上角离屏幕可用区域左上角的距离 |
| `--place` | `center` `top-left` `top-right` `bottom-left` `bottom-right` |
| `--fullscreen` | `on` 或 `off`。`on` 不能和大小、位置一起用 |

只在播放视频时可用，返回调整后的 `width` `height` `x` `y` `fullscreen`。播放结束后，窗口回到原来的大小和位置。全屏时，系统可能切换到 Aroha 所在的桌面。

## 状态

`aroha status` 返回：

| 字段 | 说明 |
|---|---|
| `playing` | 是否打开了内容，暂停时也是 `true` |
| `inRoom` | 是否在一起看的房间里 |
| `phase` | `loading` `playing` `paused` `buffering` `ended` `failed` |
| `title` `season` `episode` `episodeTitle` `id` | 正在播放的内容，没有时为 `null` |
| `position` `duration` | 单位秒 |
| `paused` `speed` `hasNext` `hasPrevious` | |
| `states` | `window` 是窗口的位置和大小，`volume` `mute` `subtitles` 是当前的设置，`track` 是全部字幕和音轨：`[{"kind":"subtitle","id":1,"title":"简体中文","selected":true}]`。开着的模块也在这里，如 `danmaku` `upscaling` `interpolation` |

没有打开内容时，只有 `playing`、`inRoom` 和 `states`。

## 订阅状态

```bash
aroha watch
```

先输出一行当前状态，之后每次变化再输出一行，格式和 `status` 一样，直到结束这条命令或 Aroha 退出。要陪用户看、或等某件事发生时用它，不要反复调用 `status`。

正常播放时位置前进不算变化，跳转算。两行之间的位置用 `position` 加上经过的时间乘以 `speed` 推算。变化很快时只保证送到最新的状态。窗口被拖动不会单独通知。最多同时有 4 个程序订阅，再多返回 `busy`。

## 观看记录

```bash
aroha history --days 30 --limit 50
```

用户要先在模块设置里打开「允许读取观看记录」，否则返回 `history_not_allowed`。返回 `total` 和 `items`，最近的在前，每条有 `title` `start` `end` `minutes` `completed`，知道时有 `id` `season` `episode`。

## 其他动作

`aroha actions` 列出现在能用的动作和参数，每个动作还有：

| 字段 | 说明 |
|---|---|
| `phrases` | 用户可能怎么说，以及对应的参数，如 `{"text":"大声点","arguments":{"by":10}}`。只是例子，不是全部说法 |
| `certainty` | 从语音判断用户意图时要多确定。`usual` 可以直接执行，`high` 会换片或关闭播放，听得很确定才执行 |

其中没有单独命令的动作，这样调用：

```bash
aroha run 动作 名称=值
```

## 退出码

| 退出码 | 错误码 |
|---|---|
| 0 | 成功 |
| 1 | 其他错误，如 `playback_failed` `interrupted` `screenshot_failed` `window_failed` |
| 2 | `invalid_argument` 参数不对，`invalid_request` 请求无效，`unavailable` 没有这个动作或模块没有开启 |
| 3 | `module_disabled` 用户没有打开「终端与 Agent 控制」 |
| 4 | `not_running` Aroha 没有运行，`not_ready` 还没准备好，`timeout` 超时，`busy` 命令太多 |
| 5 | `not_found` 没有找到，或者已经不在了，`ambiguous` 不能确定是哪一个，`episode_required` 没说第几集，`episode_not_found` 没有这一集，`no_next` `no_previous` 没有下一集、上一集，`no_track` 没有这条字幕或音轨 |
| 6 | `server_unreachable` 有服务器连不上，或者登录失效 |
| 7 | `not_playing` 没有正在播放的内容 |
| 8 | `history_not_allowed` 用户没有允许读取观看记录 |
