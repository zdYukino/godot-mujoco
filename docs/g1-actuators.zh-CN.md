# G1 关节驱动与验收交接

`examples/g1_passive/G1.tscn` 直接使用当前保存的 G1 场景。29 个铰链关节各有一个 `position` 驱动；自由基座、重力、接触、地板、Heightfield、手工节点、相机和查看器配置继续使用。模型没有站立、平衡或行走策略，手动修改目标后仍可能倒地。

## 打开与手动控制

1. 按[安装说明](linux-install.zh-CN.md)构建扩展，用 Godot 4.7.2 .NET 导入 `examples/g1_passive/project.godot`，等待资源导入。
2. 在编辑器选中 `Runtime/G1_1` 下的 **Actuators** 集合，搜索一个肩关节或腿关节，查看所选驱动的设计字段。每个 Model 只有一个集合，驱动记录没有各自的 3D 节点。
3. 按 F5 运行。在同一集合的实时控制区域检查对应运行实例；存在多个匹配实例时，显式选择目标。输入范围内的小幅目标，例如相对保存值 ±0.02 rad，并应用。
4. 以界面显示的**原生确认值**判断写入结果。被拒绝时保留此前的控制值，按反馈检查范围、实例或编译状态。暂停和单步均保留已应用的临时目标。
5. 按 F8 停止，再按 F5，检查恢复保存的初始控制。临时控制不会写入源、Undo 或场景；示例脚本也不会逐帧覆盖目标。

原版运行面板的 Joint/Control 控件与编辑器实时详情操作同一个物理世界。Tab / Shift+Tab 开关左右面板，F1 打开帮助，F11 打开独立的 Godot 附加功能。渲染切换和 actuator 显示选项见[查看器说明](../addons/godot_mujoco/viewer/README.md)。原生显示需要按[示例说明](../examples/g1_passive/README.md)配置模型传输预算。

## 保存的驱动参数

| 项目 | 当前约定 |
| --- | --- |
| 范围 | 左右腿各 6、腰部 3、左右手臂各 7，共 29 个原始标量关节 |
| 名称与身份 | `<原始关节名>_position`，确定生成且在重复准备时保留的源 ID |
| 传动与增益 | `gear=1`、`kp=10`、`kv=5` |
| 位置目标 | 原生铰链单位 rad；控制范围取该关节的原生编译边界 |
| 标量力矩限制 | 原始 URDF 经固定 manifest 校验后的 `±effort` |
| 关节聚合限制 | 原有 joint `actuatorfrcrange` 单独保留 |
| 保存初始控制 | `gear[0] * q_initial`，取作者源实际初始姿态；当前 29 个值为 0 |

`Runtime` World 保存唯一作者文档，`G1_1` 和地板 Model 是作用域视图。在集合中修改设计参数或初始控制后，使用既有 Undo 和 Ctrl+S 保存。运行期间发布设计变化会暂停物理，候选编译成功后需要手动继续。`reset_initial` 恢复设计初态；checkpoint 重置恢复此前捕获的运行状态。

准备辅助只在导入得到的私有机器人 Resource 上添加驱动，之后才合并到 World；不可把完整 canonical `Model.design` 当成独立机器人源传给辅助。重复调用保留已有驱动参数、ID 和保存控制，名称或 ID 冲突会整次拒绝。

日常直接打开项目即可。隔离组装和原始 URDF 重建入口见[示例准备说明](../examples/g1_passive/README.md#开发者隔离组装与源模型重建)。`REBUILD=1` 从种子布局生成独立场景，应使用新的 OUT；不要用它覆盖手工保存的原场景。

## 必要检查入口

从仓库根目录运行；输出目录须不存在或为空：

```sh
GODOT_BIN="$PWD/third_party/godot/Godot_v4.7.2-stable_mono_linux.x86_64"
G1_CHECK_OUT=$(mktemp -d /tmp/gmj-g1-source-check.XXXXXX)
python3 tests/actuator_parity/g1_check.py \
  --godot "$GODOT_BIN" --out "$G1_CHECK_OUT"
```

入口先冻结实际示例和完整插件，运行真正的隔离组装及导入，解析相关脚本，再检查当前 canonical 源的 29 路原生映射、增益、限制和初始值。私有 URDF 导入覆盖非零初始姿态、重复准备、保留调参、冲突拒绝和源哈希拒绝。原场景、资源、URDF/STL 和插件输入在结束时校验不变。

输出 `manifest.json`、严格日志、`capture/capture.json`、独立 `capture/intent.json`、实际源结构模型 `capture/source.mjb` 和 `completion.json`。结果仅代表源结构及准备流程；`full_acceptance` 固定为 `false`。它不执行完整数值轨迹、GUI/F5、性能或全量回归。

## 使用者完整验收（本轮 NOT RUN）

独立数值参考、专用测试原生构建和完整命令见 [actuator parity 验证说明](../tests/actuator_parity/VALIDATION.md)。测试构建只用于隔离数值采样；实际 GUI 和 CPU 测量使用正常未插桩构建。两个渲染器共享同一物理权威，切换渲染器不能替代独立数值比较。

| 检查 | 需要记录的结果 |
| --- | --- |
| 实时手臂与腿 | 各选一个关节，以小目标操作实际详情，记录请求、原生确认值、正确目标和其他关节控制 |
| 暂停、单步、重置、停止重启 | 暂停与单步保留临时目标；设计初态重置与下次 F5 恢复保存值；停止后旧详情无法继续发送 |
| 编辑与保存 | 搜索、增删、改名、类型/目标/范围修改、无效输入、Undo/Redo，普通 Ctrl+S 后关闭并用新进程重开 |
| 集合与显示 | 每个 Model 一个集合；列表和标记互选；选择其他节点隐藏编辑器标记；运行显示服从显式选项 |
| 独立数值 | 小 hinge/slide × motor/position/velocity 矩阵、符号/非单位 gear/限制，以及实际自由基座 G1 的 29 路有界轨迹 |
| 生命周期与兼容 | 同名双实例隔离、旧回调拒绝、重连和停止清理，以及 control/runtime preset、typed control 与完整 node-authoring 回归 |

实际 G1 的 CPU 门槛也尚未执行。以下入口从既有 G1 CPU 规程适配，使用当前 canonical World 和 G1 作用域，在独立项目中采样：

```sh
G1_PROFILE_OUT=$(mktemp -d /tmp/gmj-g1-cpu.XXXXXX)
python3 tests/actuator_parity/g1_profile.py \
  --godot "$GODOT_BIN" --out "$G1_PROFILE_OUT"
# 在已确认属于本次验收的显示器上采样，可显式追加 --display :1。
```

使用正常未插桩插件；运行前结束本次验收的其他构建和测试进程。默认 headless 只采 CPU 路径，显式 `--display` 可在图形编辑器中采样；二者都不执行真实鼠标键盘验收，也不证明图形交互或实际 FPS。入口保留 25 次扫描/协调、5 次刷新、30 次 getter 预热及 1001 次 getter 读取，并记录集合列表、筛选和所选驱动路径。

门槛为同步打开 ≤3000 ms；至少 20 次稳定扫描的中位数 ≤5 ms、最大值 ≤10 ms；刷新、普通源应用和所选驱动源应用的同步 CPU 时间 ≤40 ms；既有 getter 中位数 ≤0.1 ms。`profile-result.json` 单列 Inspector 提交的同步 CPU 时间及等待异步提交/原生就绪的端到端墙钟时间；源快照应用 CPU 测量不包含后台编译，也不能作为完整交互延迟。

另行观测原生编译次数，先验证观测器正例，再检查正常保存后的独立热重开为零次编译，空闲与选择不产生持续作业。此 CPU 入口的 compiler serial 只统计请求，不代替原生编译观测。编译插桩结果与未插桩 CPU 数据分别记录；CPU 入口同样保留 `full_acceptance: false`。

请保留完整日志、输入哈希、失败步骤和截图；自由基座倒地本身不构成数值不一致。旧无驱动倒地和热添加记录保留在示例 README 中，不作为当前驱动场景的通过证据。
