# Masso 单组视频回放

在摄像工作树根目录运行。需要安装 Xcode 的 Mac。脚本通过 low_memory_build.py 调用本机 Swift 和 macOS Vision，从当前 App 源文件按声明名称提取相关代码。声明调整后需核对提取范围。本机 iOS 模拟器缺少姿态模型。视频仅在本机解码，不上传。示例素材来自本机已有的生成演示，视频不进仓库。

```sh
python3 scripts/camera_replay.py scripts/camera_replay_demo.json \
  --videos "$HOME/Projects/Maso-iOS/design/muscle-3d-demo/fitness-assets/handoff/core100/review-65-20261017/videos"
```

实拍时把视频和自己的清单放在本机 .tmp/ 下，省略 --videos 即按清单所在目录查找视频。每条记录对应一个已经进入训练的计次组，从原速视频开头按秒标注完整往返结束时间。先标注，再看预测。示例：

```json
[
  {"id":"curl_01","file":"curl.mov","movement":"curl","facing":"front","reps":[2.4,5.1]},
  {"id":"pickup_01","file":"pickup.mov","movement":"curl","facing":"front","reps":[]}
]
```

- movement 对应计划指定的 squat、lunge、press、curl、hinge、row、other。facing 为 front 或 rear，指镜头。视频按文件显示方向解码。负样本用准备测试的动作类别，reps 留空数组。示例 plank 用 other 测静止误计，线上计时训练另有排除条件。
- 每 120 ms 取一帧，使用视频时间及 Vision、App 关节映射、人物锁定、计数、语音决策、姿势提示和自动结束规则。记录首次自动结束后继续分析剩余画面。离线结果不测设备吞吐、实时掉帧、扬声器延迟或 SwiftUI 显示。
- 每次生成独立 .tmp/camera-replay/run-*/report.json。exactCounts 只看每组总数。按时间顺序一对一匹配，默认容差 ±0.5 秒，可用 --tolerance 调整。offsets 为预测减标注，负数表示提前。extra、missed 分别列出多报和漏报时间。precision 和 recall 按全部事件汇总，无分母时为 null。执行成功表示回放完成，准确率需单独查看。
- events 的 phase 和 signal 记录动作阶段及休息信号变化，speech 是拟播内容，form 是纠正提示编号，autoEnd 是拟结束时间。准确性需结合原片、提示生效区间和独立动作质量标注复核。detected 是 Vision 返回至少一人的帧数，heldFrames 是短暂丢失时保留轮廓且不送入计数器的帧数。
- 演示样本使用 3 fps 抽帧目测标注，完成时刻为近似值。实拍应另建清单，记录动作、视角、遮挡、速度、负样本和独立复核结果。避免将同一视频的重复回放计作不同样本。


## Pull-up V2 离线对照

V2 由独立开关控制，默认关闭。离线回放同样默认走旧路径；只有传 `--pullup-v2` 且清单每条带稳定 `exercise_id` 时才走 V2。实时目标采样改为 ≥12 Hz，离线建议 `--interval 0.0667`。加 `--trace` 会在本次 run 目录写 `trace-<id>.jsonl`，只含去标识化的关节坐标、有效掩码、尺度、特征、状态、拒绝原因、repID、计次提交时间及语音排队/软件开始时间，不含视频、图片、姓名或账号。

```sh
python3 scripts/camera_replay.py .tmp/pullup-v2/manifest-v2.json --pullup-v2 --trace
```

旧路径基线只做同一片段的对照；不要把旧标注不完整或另一轮的引体多计混为当前结果。
