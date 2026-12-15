# i18n Workflow — 多语言适配工作流

## 当前打包状态

语言选择器只展示 App 包内实际存在 `.lproj` 资源的语言。App 目前打包 12 种语言：`en / zh-Hans / zh-Hant / ja / ko / es / fr / de / it / pt-BR / ru / ar`。新增语言前必须先补齐资源并验证打包；系统语言不在已打包列表时回退到英文。

除英文和简体中文外，本次新增文案由离线机器翻译生成，属于可用初稿，不能标记为母语校对完成。发布前应由目标语言审阅者检查界面用语、训练动作术语、占位符、文字长度、阿拉伯语 RTL 和系统权限说明。

每次增加或修改功能，都要同步检查所有目标语言的 UI 文案、系统权限文案、空状态、错误提示、无障碍标签和日期/数字格式。新语言只有在翻译完整、资源打包且通过检查后才能加入 `CFBundleLocalizations` 与语言选择器；机器翻译应在发布前完成语言审校。

---

## 日常工作流 (3 步)

### Step 1: 写 SwiftUI 代码

加 string literal 给 `Text` / `Button` / `Label` / `.navigationTitle` / `NSLocalizedString` — 这些 API 自动走 LocalizedStringKey 查表:

```swift
Text("Hide older workouts")         // ✓ 自动 i18n
Button("Save", action: save)         // ✓ 自动 i18n
.navigationTitle("Customize")        // ✓ 自动 i18n
NSLocalizedString("My Workout", comment: "")  // ✓ 显式查表

// ❌ String 类型变量 — 不走 i18n, 直接显示
let title = "Hello"
Text(title)  // 中文用户看英文!
```

**例外**: 用 String 变量时, 显式调 NSLocalizedString:
```swift
let key = data.someStringKey
Text(LocalizedStringKey(key))  // 或 NSLocalizedString(key, comment: "")
```

### Step 2: lint 检测缺失

```bash
python3 scripts/lint_translations.py
```

输出:
```
🔴 UNREGISTERED (3) — swift 用了字面量但 en.lproj 没 key:
  • "Hide older workouts"
      ↳ Maso/Views/Screens/HistoryScreen.swift

🟡 MISSING TRANSLATIONS — en 有但其它 lproj 漏:
  zh-Hans: 0 missing
  ja: 3 missing
  ...
```

CI 模式 (有问题 exit 1, 用 pre-commit / GitHub Actions):
```bash
python3 scripts/lint_translations.py --check
```

### Step 3: auto-translate 自动补缺失翻译

先把新 key 加到 **en.lproj/Localizable.strings** (这是 source of truth):

```
"Hide older workouts" = "Hide older workouts";
```

然后自动翻译其它 11 种:

```bash
export ANTHROPIC_API_KEY=sk-ant-xxx     # 申请: https://console.anthropic.com/
python3 scripts/auto_translate.py
```

该脚本按批次翻译英文显示文案并保留稳定的英文查找 key。自动翻译是初稿，发布前仍需检查语境、占位符、品牌名及 RTL 布局。

Review diff:
```bash
git diff Maso/Resources/*.lproj/Localizable.strings
```

满意就 commit. 不满意手工改对应 lproj.

---

## 备选: OpenAI 后端

如果你有 OpenAI key 不想用 Anthropic:
```bash
export OPENAI_API_KEY=sk-xxx
python3 scripts/auto_translate.py --backend openai
```

GPT-4o-mini 也够用, 翻译质量略差但便宜.

---

## Dry-run 看效果

```bash
python3 scripts/auto_translate.py --dry-run
```

只打印, 不写入. 确认翻译质量再正式跑.

---

## 单语言修

想只补某个语言 (e.g. 只补日语):

```bash
python3 scripts/auto_translate.py --lang ja
```

---

## 特殊场景

### Exercise 名字 (873 个动作)

走 `Maso/Resources/zh-Hans.lproj/ExerciseNames.strings` (单独 strings table).
更新走 `scripts/translate_exercise_names.py` (基于关键词模式批量生成).

### Brand / 不需要翻译的 string

加到 `scripts/lint_translations.py` 顶部的 `SKIP_LITERALS` set:

```python
SKIP_LITERALS = {
    "MASSO", "Masso", "PRO",
    "exercise-set",  # accessibility identifier
    ...
}
```

### Plural / Stringsdict

%d 复数形式 (e.g. "1 workout" vs "5 workouts") iOS 标准走 `.stringsdict` 文件.
当前 Masso 用简单 `%d workout(s)` 兼容多数语言, 没用 stringsdict.
后续如果需要精确复数: 单独写 `Localizable.stringsdict`.

---

## CI Integration (可选)

在 `.github/workflows/lint.yml` 加:

```yaml
- name: Check i18n
  run: python3 scripts/lint_translations.py --check
```

或 pre-commit hook (`.git/hooks/pre-commit`):
```bash
#!/bin/bash
python3 scripts/lint_translations.py --check || exit 1
```

---

## 总结流程

1. 加 Swift 文案时优先使用 `Text("...")` 等本地化 API；动态 `String` 显式经过本地化查表。
2. 把英文显示文案作为稳定 key 注册在 `en.lproj/Localizable.strings`。
3. 跑 `python3 scripts/lint_translations.py`，确认新增/修改的 key 在每个已支持语言中都有值。
4. 批量翻译可运行 `python3 scripts/auto_translate.py --lang <locale>`；缺少 API 凭证时不得把英文复制进其他语言资源冒充翻译。
5. 检查差异和占位符，构建 App，并在每个新增语言下验证页面后，才将该语言加入 `CFBundleLocalizations`。

后续功能的完成条件之一是多语言资源和检查同步完成；不可把本地化留作之后的清理事项。
