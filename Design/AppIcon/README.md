# JunTone 图标设计探索

## 应用资源接入（2026-11-09，0.0.24 本地预览）

用户确认继续制作图标资源。使用内置 imagegen 对暂定原图进行背景提取，得到带 alpha 的 `juntone-icon-master.png`（1254 × 1254）；保留尖旗 J 形与原蓝色唱片。原选定图完整保留，[提取提示词](production-prompt.txt)另存，不覆盖历史设计。

使用系统 `sips -z` 从母图生成 `JunTone/Resources/Assets.xcassets/AppIcon.appiconset` 的 10 个 mac 槽位：16、32、128、256、512 点各含 1x / 2x，实际覆盖 16–1024 像素。两个应用配置均指定 AppIcon，由 Xcode 生成 AppIcon.icns、Assets.car 与图标 Info.plist 字段。无运行时设置图标、缓存清理、第三方依赖或新权限。

Debug / Release 构建、资源尺寸/RGBA 核对和 229 项回归通过；Finder 简介的标题小图标与主图标显示正确，正常应用恢复 188 首与已有偏好。Dock 自动化入口两次超时，未获得实际 Dock 截图；完整浅深色与 macOS 26 仍未验收。源码与资源保持本地，未提交/推送。

后续 Dock 修复：用户截图显示占位图标；核对仅一个正常实例，应用内“关于”窗口、包资源和 Launch Services 的图标字段均正确。退出后只更新该构建应用目录的修改时间，并用系统 `lsregister -f` 刷新该应用注册，再重新打开。用户随后明确确认 Dock 已显示新图标；未重启 Dock、清理全局缓存或修改运行代码。以上人工确认补足实际 Dock 显示验收，完整主题矩阵仍待完成。

## 当前暂定稿（2026-11-09，用户确认）

用户以附图明确暂定第六轮第一次生成的**尖旗版本**。已将该原图完整复制为 [`juntone-icon-selected.png`](juntone-icon-selected.png)，后续制作应用图标以此为设计依据；不是下方的平头折旗 `juntone-icon-v6.png`。与用户附件的 SHA-256 一致：`8aa7f3d435bea69c4d99e0b7c04fc926154798b04296bf8b022bdef82b37d5ec`。

此稿由内置 imagegen 基于第一版编辑，提示词见 [v6-prompts.txt](v6-prompts.txt) 的 Pass 1。视觉方向已暂定；图片仍有展示用灰色外背景，透明边缘制作、多尺寸 AppIcon 资源、Dock 实际显示和浅深色对照尚未完成。本轮仅保存选型，不改图形、工程或运行数据，未提交/推送。

## 第六版：保留 J 形弧线（2026-11-09）

用户指出第五版过于接近通用音乐图标，确认继续查看保留第一版个性的局部调整。第六版 `juntone-icon-v6.png` 保留原底色、唱片与 J 形下弧；左端去尖尾并加宽，右侧稍微挺直，顶端改短折旗。初次编辑的尖旗由助手判断仍有鸟喙联想，追加编辑为平头下折；用户随后选择了前一个尖旗版本，见上方暂定稿。

内置 imagegen 两次编辑生成，[完整提示词](v6-prompts.txt)。本轮仅设计预览，灰色外背景用于展示，尚未接入应用，也未实测小尺寸或取得用户视觉认可。历史设计稿保留，无运行代码变更。

## 第五版：回到第一版调整（2026-11-09）

用户更喜欢第一版的感觉，希望消除白蛇联想、加强音符识别。以第一版 PNG 为编辑目标，保留蓝色圆角底、唱片纹理与柔和质感；白色标记改为椭圆符头、接近直立的符杆和短曲旗，去掉 S 形身体与尖尾。

结果为 `juntone-icon-v5.png`，内置 imagegen 编辑生成；[完整编辑提示词](v5-prompt.txt)。灰色外背景仅供预览，尚未接入 AppIcon，未实测 Dock 小尺寸。保留之前版本作对照，本轮不改运行代码。

## 第四版方向（2026-11-09）

用户反馈第三版不像音乐播放器、金属感太重，希望简洁且有辨识度。第四版 `juntone-icon-v4.png` 改用平面“切角音符”：蓝底、暖白色几何音符，在符头与短旗重复斜切角。由内置 imagegen 生成；仍为方向稿，尚未接入 Dock，灰色外背景用于展示。实际小尺寸辨识度和用户视觉认可未验收。

第四版生成提示词：

```text
Use case: logo-brand. Create ONE new minimal macOS music player icon for JunTone / 钧天. The concept is 'Cut-note': a bespoke geometric eighth-note emblem that instantly communicates music but has an ownable silhouette.
Flat graphic design, clean solid shapes, no physical materials whatsoever. One centered squircle app tile in solid vivid deep cobalt blue on a uniform very light gray presentation background. Tile occupies 80% of canvas with generous empty outside margin. Within the blue tile, one large warm-white custom musical eighth note, optically centered. Design this as a crisp, expertly drawn brand symbol, not a stock musical character. Its lower-left notehead is a broad softly rounded tilted quadrilateral with a distinctive small 45-degree clipped lower-right corner, joined to one bold perfectly straight vertical stem on its right. At the top the stem turns right into a short confident diagonal ribbon-like flag built entirely of straight geometric edges, with a matching 45-degree cut at its end. One compact angular flag, no long tails. Notehead width about 2.5 times stem width; generous internal and surrounding negative space; emblem occupies about 45% tile width and 57% tile height. Consistent rounded outer junctions, precise crisp corners at the two signature diagonal cuts. The note should feel balanced, contemporary, friendly but refined, unmistakably music-related, highly readable at 24-32 pixels. A unique silhouette through the matching cut corners, not decorative illustration. Maximum two main colors: cobalt tile and warm-white note. Use understated modern proportions, calm ample breathing room.
No metal, no bevel, no emboss, no texture, no shine, no glass, no heavy shadow, no gradients, no vinyl record, no play triangle, no bells, no waveform, no snake-like curved strokes, no circle of dots, no letters or wordmarks, no tiny details, no watermark, no mockup. Do not imitate an existing app icon. Deliver just one original app-icon concept.
```

## 第三版方向（2026-11-09）

用户认为唱片与播放三角过于普通。第三版 `juntone-icon-v3.png` 采用“悬钟”方向：深蓝底、银白色几何声钟与下方共鸣短线。内置 imagegen 生成；仅为视觉探索，灰色外背景用于展示，尚未接入应用，也未验证小尺寸。品牌图形是否成立继续以用户反馈为准。

第三版生成提示词：

```text
Use case: logo-brand. Design a distinctive third app-icon concept for JunTone / 钧天, a refined native macOS local music player. Single isolated rounded square icon on pale warm-gray presentation backdrop, front-facing orthographic view, no text, no sheet of variations, no mockup. The design direction is 'Suspended Tone': an original modern sculptural emblem loosely inspired by the silhouette of an ancient suspended musical bell, simplified into architectural geometry. NOT a conventional notification bell.
Deep midnight-cobalt rounded-square tile, soft subtle blue illumination from lower right, restrained premium macOS material finish. The sole central emblem is a broad, squat sculptural silver-white acoustic bell slab occupying roughly half the tile width and half its height. A flat narrow top, broad angular sloping shoulders, straight sides widening gently toward its flat base, elegant small central trapezoid notch cut UP into the bottom edge. The top has ONE small tall rounded-rectangular suspension slot cut through the silver body revealing blue behind. The bottom notch is shallow, confidently geometric, no hanging clapper. A small crisp offset beveled edge adds subtle brushed-aluminum thickness, front dominant not exaggerated 3D. This distinctive monolithic shape must read as an intentional musical instrument / acoustic sculpture, not a notification bell, letter, animal or robot. One short detached horizontal silver sound dash below the notch echoes resonance, centered, generous separation, no other ornament. Emblem optically balanced and bold enough at 32 pixels. Quiet original identity, contemporary industrial design, precise silhouette, restrained contrast, beautiful negative space, very little surface texture. Tile occupies 82% of canvas, emblem has generous internal breathing room.
Avoid ALL generic music app vocabulary: no play triangles, no vinyl discs, no concentric circles, no music notes, no waveform squiggles, no J ribbon, no headphones, no equalizer bars, no notification bell dome or clapper. No ornate historical decoration, no glyphs, no words, no watermark, no neon, no cute mascot, no animal shape. Deliver one polished concept.
```

## 第二版方向（2026-11-09）

用户反馈白色 J 形声波像白蛇。第二版 `juntone-icon-v2.png` 移除曲线标记，改为唱片中心的白色播放三角，保留蓝色底。使用内置 imagegen 生成，灰色背景仅用于概念展示；尚非透明的生产 AppIcon，未接入应用。第一版保留作对照。

第二版生成提示词：

```text
Use case: logo-brand. Asset: second concept for JunTone (钧天), an elegant macOS local music player app icon. Create a single centered front-facing rounded-square blue app icon on a uniform pale neutral gray presentation background. One icon only, no text or labels. Rich restrained cobalt blue rounded square with subtle enamel depth, broad smooth corner radii, very subtle top-left lighting. Center a large dark indigo vinyl record with just two faint widely spaced concentric circular grooves. At the center of the disc place a small but clearly legible solid porcelain-white equilateral PLAY triangle pointing right, gently rounded corners, optically centered. This is the only bright white element. The triangle is a simple straight-sided compact geometric shape, no curves or tails. Icon should feel balanced, quiet, polished and distinctive for desktop software. Strong clean shapes, generous negative space, readable at small Dock sizes. Tile occupies about 82% of canvas width. Avoid: letter J, snakes, serpents, ribbons, waves, swooshes, animal forms, tails, musical notes, headphones, equalizers, sparkles, exaggerated glossy effects, tiny details, third-party branding, words, watermark. This is a visual concept preview, not a mockup in a computer or phone.
```

## 第一版记录

2026-11-09。用户提出先设计一版图标，当前为视觉方向预览，未接入应用资源或替换 Dock 图标，未提交/推送。

文件：`juntone-icon-v1.png`，1254 × 1254，带 alpha 的 PNG。使用内置 imagegen 生成；保留第一版。一次透明边缘清理尝试没有改善，因此不选用该变体。图形方向为蓝色圆角底、唱片纹理与白色 J 形声波；与应用蓝色强调色呼应。

尚待：透明边缘精修、16/32/64 像素辨识度检查、浅深色 Dock 对照，以及正式 AppIcon 资源接入。本轮只新增设计素材，无运行代码、权限或数据变更，不触发构建/业务测试。

## 生成提示词

```text
Use case: logo-brand.
Asset type: first concept for the macOS Dock app icon of JunTone (钧天), a refined native local music player.
Create ONE polished square app icon, front-facing, centered, no presentation board or device mockup. Transparent canvas outside the icon. A softly rounded macOS-style square tile occupies about 84% of the square canvas, balanced safe margins. Rich cobalt-to-deep-azure enamel tile with restrained material depth and a subtle beveled edge; elegant, calm, professional desktop software, not a game.
Within it, a single bold circular vinyl-inspired emblem: a slightly darker blue disc, just two broad subtle concentric grooves, with a bright porcelain-white fluid J-shaped sound ribbon cut into the center. The J ribbon should feel like a musical gesture / single smooth waveform and be the sole dominant identifying mark, with a gently rounded upper terminal. Strong crisp silhouette and generous negative space, readable at 32px. Disc and J optically centered, no fiddly decorative details. Soft top-left studio lighting, very subtle ambient shadow, refined current macOS icon material feel without excessive gloss.
No words, no letters spelling the brand, no labels, no tiny text, no equalizer bars, no headphones, no extra music notes, no sparkle, no neon glow, no third-party logos. Original design. Deliver just the single isolated app icon with transparent exterior.
```
