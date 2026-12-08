# KuroCat 的动作控制，以及灰白桌宠的建模选择

研究基于 KuroCat 的 `main` 提交 `a767d3d`（包版本 5.1.7）、DesktopPet 当前工作树以及仓库根目录的绿幕样片。本次下载了 KuroCat 源码，核对了两边的输入、播放和渲染路径。下文的接入方案是工程建议，尚未在 macOS 13 或当前应用中实测。[上游固定版本](https://github.com/qianyiai/KuroCat/tree/a767d3d00985a01113f1cd5d41f8c6f33ffb3907) · [本地源码](../../../references/KuroCat)

## 为什么 KuroCat 能拍中不同的键

跟踪一次按键就能看清它的做法。原生层发出 `kuro-input`，前端根据当前显示模式，将同一个键码交给 2D 或 3D 引擎。两边分别维护自己的姿态、坐标和绘制逻辑。鼠标移动走相似路径，传给引擎的是归一化位置。[事件来源](../../../references/KuroCat/src-tauri/src/input_hook.rs) · [事件路由](https://github.com/qianyiai/KuroCat/blob/a767d3d00985a01113f1cd5d41f8c6f33ffb3907/src/main.ts#L2363-L2430)

| 环节 | 2D 主猫 | 3D 主猫 |
| --- | --- | --- |
| 选哪个部位动 | 将键位投影到画布，按键区、当前是否在用鼠标及尾巴规则选择左右爪或尾巴；爪目标限制在键盘表面。 | 找到对应的 3D 键帽，按区域和占用情况选爪；符合尾击规则时单独走尾巴路径。 |
| 爪尖怎样到位 | 每帧按时间差以指数插值逼近目标，不同动作跟随速度不同；敲击时再限制爪尖位置。 | 取键帽顶面世界坐标，按移动距离决定敲击时长。起点到终点平滑插值，中间叠加正弦抬爪，松键后弹簧回到悬停位置。 |
| 前腿怎样连上身体 | 用活动肩点、腕点、控制点和宽度绘制弯曲的 Canvas 轮廓；身体、眼、耳、尾分别绘制。 | 用肩点、两个控制点和腕点生成三次贝塞尔曲线，沿曲线更新有粗细变化的管状网格。尾巴使用独立曲线路径。 |

[2D 选爪、记录目标](https://github.com/qianyiai/KuroCat/blob/a767d3d00985a01113f1cd5d41f8c6f33ffb3907/src/catEngine.ts#L3034-L3192) · [2D 跟随](https://github.com/qianyiai/KuroCat/blob/a767d3d00985a01113f1cd5d41f8c6f33ffb3907/src/catEngine.ts#L4809-L4860) · [2D 画前腿](https://github.com/qianyiai/KuroCat/blob/a767d3d00985a01113f1cd5d41f8c6f33ffb3907/src/catEngine.ts#L7747-L7827) · [3D 选爪](https://github.com/qianyiai/KuroCat/blob/a767d3d00985a01113f1cd5d41f8c6f33ffb3907/src/catEngine3d.ts#L4183-L4240) · [3D 尾巴、爪尖和前腿](https://github.com/qianyiai/KuroCat/blob/a767d3d00985a01113f1cd5d41f8c6f33ffb3907/src/catEngine3d.ts#L6259-L6590)

3D 的落点会跟着道具动。`keyTopWorld` 从键帽高度中扣除当前按下深度，再应用键盘的世界变换。因此键盘发生位移、键帽下沉时，爪仍然有正确的目标。摸猫也区分部位：2D 用逻辑坐标中的椭圆和尾部曲线判断，3D 则对网格投射射线，并用头部局部坐标区分脸部区域。[键帽落点](https://github.com/qianyiai/KuroCat/blob/a767d3d00985a01113f1cd5d41f8c6f33ffb3907/src/keyboard3d.ts#L2232-L2240) · [2D 命中](https://github.com/qianyiai/KuroCat/blob/a767d3d00985a01113f1cd5d41f8c6f33ffb3907/src/catEngine.ts#L1244-L1290) · [3D 命中](https://github.com/qianyiai/KuroCat/blob/a767d3d00985a01113f1cd5d41f8c6f33ffb3907/src/catEngine3d.ts#L4086-L4120)

3D 身体也由程序生成。代码用一条截面轮廓旋转生成梨形身体，以头部节点承载眼、耳和嘴。具体行为可以同时驱动多个部位，例如踩奶时左右爪相差半个周期，头随节奏摆动；捂眼时，爪改追随头部坐标中的眼睛位置。这里的“精确”指程序知道目标和身体部位各在哪里。这个机制很适合坐在键盘前的风格化角色。要让写实猫走路、转身、落爪承重，还需要四足结构和步态设计。[身体建模](https://github.com/qianyiai/KuroCat/blob/a767d3d00985a01113f1cd5d41f8c6f33ffb3907/src/catEngine3d.ts#L1462-L1514) · [行为与爪目标](https://github.com/qianyiai/KuroCat/blob/a767d3d00985a01113f1cd5d41f8c6f33ffb3907/src/catEngine3d.ts#L6292-L6519)

对外开放的 MCP 工具 `trigger_action` 接受 `happy`、`sleep`、`tail_pat` 等枚举。外部程序可以点播已有行为，精确坐标和姿态由引擎内部计算。若你喜欢它的圆润画风，最省工的尝试是用已有皮肤字段调 `bicolor`、灰毛、白胸白爪、脸宽、身体胖瘦和局部斑点，直接使用现成动作。这条路能检验你是否接受卡通化的自己家猫。以上分析针对主猫，仓库里也有使用 WebP 图层的其他角色和演出。[动作工具定义](https://github.com/qianyiai/KuroCat/blob/a767d3d00985a01113f1cd5d41f8c6f33ffb3907/src-tauri/src/mcp.rs#L1891-L1906) · [皮肤字段](../../../references/KuroCat/src/catSkins.ts) · [其他角色素材](../../../references/KuroCat/src/assets/dafeiyu)

## 现有 DesktopPet 能接在哪里

- **已经有目标和交互时机。** 传送逻辑已使用光标位置，鼠标目标互动会启动一个目标浮层，同时交给播放引擎播一段已标记的猫咪动作。此时改动鼠标位置，现有视频里的爪尖轨迹仍由片段决定。摸猫分支也是按标签挑片。[传送与目标互动](../../../Sources/DesktopPet/TeleportController.swift) · [单次片段播放](../../../Sources/DesktopPet/PlaylistEngine.swift) · [摸猫入口](../../../Sources/DesktopPet/AppDelegate.swift)
- **要增加的是角色渲染入口。** 当前透明浮窗显示视频层或 PNG。建议保留窗口、拖拽和位置管理，给模型另设绘制路径，并把目标从屏幕坐标转换到窗口和角色坐标。现有 `refreshFrame()` 在没有活动片段时会清空画面，模型模式应有独立的更新条件。[窗口与刷新逻辑](../../../Sources/DesktopPet/PetWindowController.swift) · [媒体播放](../../../Sources/DesktopPet/ClipMedia.swift)
- **特效和省电会影响选型。** 传送会取猫的当前快照，部分特效还消费连续画面。模型渲染要能按需提供透明快照，锁屏和熄屏要能停止更新。验收时应观察透明边缘、恢复后的姿态和常驻功耗。[快照与特效入口](../../../Sources/DesktopPet/PetWindowController.swift) · [暂停状态](../../../Sources/DesktopPetCore/PlaybackSuspensionState.swift)

[项目里的绿幕样片](../../../9bcc0714258818f2cbe70b24896a9fa7_raw.mp4)有正面坐姿、歪头和侧躺，可从中挑图作外观参照。脸部深灰与白口鼻的分界、白胸、白爪和粗尾是辨识点。若希望只用固定视角轻微转头、眨眼和摆尾，可选一张坐姿帧，将眼睑、耳、头、身体、前爪和尾分层，补画遮挡处，再给各层设置支点和局部变形。若希望从坐姿站起、走到目标旁、转身再扑，建议做完整四足模型。绿幕有助于抠轮廓；镜头没有拍到的花纹、遮挡处的形状和关节权重，仍需补参考或人工设定。

同一份 3D 模型可以分两步使用。先在 Blender 里摆姿势、设置落点、离线渲染成可被现有应用导入的片段，验证坐下、歪头和抬爪时还像不像这只猫；这一阶段，播放时的落点仍然固定。外观通过后，再把同一套骨架接到实时渲染，用移动中的鼠标检验爪尖能否在运行时换目标。这样可以分别判断问题出在造型、动画，还是桌面交互。

## 给灰白猫做四足模型

1. **采集外观。** 选光照均匀的正脸、左右侧、背面和尾巴照片，补一段侧面行走视频。标出最能认出它的两三处特征，例如眼形、胸前白斑边界和某只脚的袜套高度。左右侧分别记录，照片没拍到的花纹标为待补。
2. **做网格和花色。** 从许可允许修改和目标用途的四足猫底模起步，或自建网格。先调头身比、耳距、背线和尾长，再展开 UV，把个体花纹画到独立底色贴图；保留左右不对称。第一轮按桌面显示大小比较照片和模型，优先修影响辨识度的轮廓与色块。
3. **绑定和校正。** Blender Rigify 提供 Cat 和 Basic Quadruped 元骨架。将关节对准本猫的肩胛、肘、膝、跗关节和尾根，生成控制骨架后做蒙皮，手工修肩胛抬起、后腿深蹲与尾根大幅转动时的权重。保留可重生成的元骨架与原始工程。[Blender Rigify 手册](https://docs.blender.org/manual/en/4.5/addons/rigging/rigify/basics.html)
4. **设计动作。** 呼吸或步态做成循环片段，抬爪按键做成一次动作；头部朝向、耳朵或尾尖可预留单独关节。约定哪条轨道写哪个关节，避免待机动画把交互姿势覆盖。导出 GLB 时按动作命名、采样受约束骨骼的最终运动，重新导入检查蒙皮、贴图和动作清单。glTF 支持骨骼姿态和形态键数值，Blender 的控制器与 IK 约束留在母版中。[Blender glTF 动画导出](https://docs.blender.org/manual/en/4.5/addons/import_export/scene_gltf2.html#animations)

对“拍中鼠标旁的玩具”这个动作，可先做一段蓄力和伸爪，再把实时落点交给逆向运动学（IK）求解肩、肘和腕的旋转。先让头看向玩具，用角色局部坐标判断哪只前爪够得着，再抬爪、接触和收回。目标超出臂展就先走近或放弃拍击；鼠标突然跳走时应允许动作取消。Three.js 的 CCDIKSolver 是可用的一种运行时求解器，目标、末端和可旋转关节需要在模型中明确映射。[Three.js IK 文档](https://threejs.org/docs/pages/CCDIKSolver.html)

## macOS 播放路线

| 路线 | 已核对的能力 | 决定采用前要验证 |
| --- | --- | --- |
| 原生 AppKit + RealityKit + USDZ | macOS 的 `ARView` 可嵌入 AppKit；RealityKit 可加载 USDZ、枚举和播放受支持的动画。对带蒙皮的 `ModelEntity` 可按 `jointNames` 查索引，修改并写回对应的局部 `jointTransforms`。Apple 明示活动动画可能覆盖该写入。SDK 将 `IKComponent` 的可用版本标为 macOS 15 起。[Apple 视图](https://developer.apple.com/documentation/realitykit/arview) · [资产格式](https://developer.apple.com/documentation/realitykit/loading-entities-from-a-file) · [关节变换](https://developer.apple.com/documentation/realitykit/hasmodel/jointtransforms) · [IK 组件](https://developer.apple.com/documentation/realitykit/ikcomponent) | 用 Blender 导出带贴图和骨架的 USDZ；逐层检查实体能枚举出哪些动作、关节。实测最低系统上的窗口透明、动作切换和播片时单骨追踪；如需兼容 13，可先用预制抬爪动作或自行计算有限角度的转头。[Blender USD 导出](https://docs.blender.org/manual/en/4.5/files/import_export/usd.html#exporting-to-usd-files) |
| AppKit + WKWebView + Three.js + GLB | `GLTFLoader` 返回场景和动作列表，`AnimationMixer` 按时间推进，`AnimationAction` 支持循环、单次播放和交叉淡化。适合先在浏览器里确认骨架、花纹和动作是否正确。[模型加载](https://threejs.org/docs/pages/GLTFLoader.html) · [混合器](https://threejs.org/docs/pages/AnimationMixer.html) · [动作切换](https://threejs.org/docs/pages/AnimationAction.html) | 浏览器预览通过后，再看 macOS 13 实机的 WKWebView。用本地资源离线加载，逐层检查画布、网页、视图与桌面窗口的透明合成；核对鼠标事件、隐藏暂停和 WebContent/GPU 进程能耗。 |

本机在 arm64、macOS 27.3、Swift 6.4 上，以 `swiftc -typecheck -target arm64-apple-macosx13.0` 验证了原生视图挂接、实体加载、动画调用及按名称修改单个关节的代码。验证范围是部署目标上的 API 可用性。两种方案的透明效果、具体猫资产的蒙皮和功耗均待运行验证。

## 首轮验收

| 场景 | 可观察的通过条件 |
| --- | --- |
| 认猫 | 桌宠实际显示尺寸下，将正面及左右侧截图与原照并排；主人能辨认预先选定的特征，转身时左右花纹各在原侧。 |
| 输入驱动 | 待机时把鼠标缓慢移到两侧，头部转动有角度上限；分别触发左右按键，相应爪抬落，释放后回到待机。快速交替时不重置整个身体姿势。 |
| 动作质量 | 正侧面循环观察待机、抬爪及复位；前爪支撑时锁在接触点，肩胛无塌陷，尾根无折角，循环接缝无明显跳帧。 |
| 桌面合成与开销 | 在深色、浅色和图案壁纸上看轮廓及透明边缘；同一台 Mac、同尺寸和时长对照现有视频模式，记录可见与隐藏时的 CPU、内存、能耗和卡顿，恢复后输入仍有效。 |
