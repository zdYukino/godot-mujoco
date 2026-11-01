@tool
extends "res://gallery.gd"
@export var collision_definitions: Resource
func help_title() -> String: return "G1 关节驱动示例"
func help_description() -> String:
	return "真实 Unitree G1，29 个 position 驱动，自由基座、重力和地面接触保留。起始增益 kp=10、kv=5，目标取自保存的初始关节姿态；这是手动关节响应示例，不提供站立、平衡或行走策略。\n\n在编辑器选中 G1 的 Actuators 集合并选择关节，在实时详情中向选定运行实例发送临时目标（铰链单位 rad）；暂停及单步保留临时目标，停止后下次运行使用保存的初始值。示例脚本不会逐帧覆盖控制。\n\n双击选择、Ctrl+拖动施力；暂停时按 MuJoCo 规则调整姿态。Rendering / Group enable 管理显示，Tab / Shift+Tab 开关左右面板，F1 帮助，F11 Godot 附加功能。设计参数与初始值在编辑器修改、撤销和保存；临时控制不会回写设计。"
