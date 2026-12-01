@tool
extends RefCounted
const F = preload("res://scene_fixtures.gd")
const Merge = preload("res://addons/godot_mujoco/model/author_merge.gd")
const Dialog = preload("res://addons/mujoco_editor/mjcf_import_conflicts.gd")

var checks: Array[Dictionary] = []
var plugin: EditorPlugin

func check(condition: bool, message: String) -> void:
	checks.append({"name":message, "passed":condition})
	if not condition: print("FAIL ", message)

func select(dialog, path: String, value: int) -> void:
	var control: OptionButton = dialog.choice_controls[path]
	control.select(value)
	control.item_selected.emit(value)

func clear(dialog, path: String, value: bool) -> void:
	var control: CheckBox = dialog.clear_controls[path]
	control.button_pressed = value
	control.toggled.emit(value)

func run(editor_plugin: EditorPlugin) -> void:
	plugin = editor_plugin
	var base_result := F.source("import_base", "dialog_base")
	var incoming_result := F.source("incoming_globals", "dialog_incoming")
	check(base_result.error.is_empty() and incoming_result.error.is_empty(), "real comparison input files parse")
	if not base_result.error.is_empty() or not incoming_result.error.is_empty():
		finish(); return
	var base: Resource = base_result.design
	var incoming: Resource = incoming_result.design
	var before: Dictionary = base.author_snapshot()
	var original: Dictionary = incoming.author_snapshot()
	var operation: Dictionary = Merge.plan(base, incoming, {"group_id":"dialog_incoming"})
	check(operation.error.is_empty(), "dialog receives the production immutable merge plan")
	if not operation.error.is_empty(): finish(); return
	var dialog := Dialog.new()
	plugin.get_editor_interface().get_base_control().add_child(dialog)
	var submitted: Array[Dictionary] = []
	var cancelled: Array[bool] = []
	dialog.choices_submitted.connect(func(choices: Dictionary, amendments: Dictionary):
		submitted.append({"choices":choices.duplicate(true), "amendments":amendments.duplicate(true)}))
	dialog.cancelled.connect(func(): cancelled.append(true))
	dialog.present(operation)
	await plugin.get_tree().process_frame
	if DisplayServer.get_name() != "headless":
		var work_area := DisplayServer.screen_get_usable_rect(dialog.current_screen)
		if dialog.is_embedded():
			work_area = Rect2i(dialog.get_parent().get_viewport().get_visible_rect())
		var window_rect := Rect2i(dialog.get_position_with_decorations(), dialog.get_size_with_decorations())
		check(work_area.encloses(window_rect), "the comparison opens inside the available window area")
	var feedback: Label = dialog.find_child("ImportConflictFeedback", true, false)
	check(dialog.name == "MjcfImportConflicts" and dialog.get_ok_button().name == "ApplyImportChoices"
		and dialog.get_cancel_button().name == "CancelImportChoices", "the real comparison dialog has stable selectable controls")
	check(dialog.choice_controls.size() == 4, "four actual differences appear as independent controls")
	check(dialog.choices_snapshot().is_empty() and dialog.get_ok_button().disabled,
		"no per-attribute choice is preselected and an incomplete plan cannot be approved")
	for path in dialog.choice_controls:
		check(dialog.choice_controls[path].get_meta("mjcf_conflict_path") == path,
			"comparison control identifies its full attribute path: " + path)
	select(dialog, "option/@cone", 1)
	select(dialog, "option/@timestep", 2)
	select(dialog, "visual/headlight/@active", 1)
	select(dialog, "visual/headlight/@diffuse", 2)
	var choices: Dictionary = dialog.choices_snapshot()
	check(choices == {"option/@cone":"overwrite", "option/@timestep":"discard",
		"visual/headlight/@active":"overwrite", "visual/headlight/@diffuse":"discard"},
		"one comparison holds mixed overwrite/discard choices independently")
	check(dialog.get_ok_button().disabled and is_instance_valid(feedback) and not feedback.text.is_empty(),
		"a complete but source-inconsistent choice set shows feedback and cannot commit")
	check(dialog.clear_controls.has("asset/skybox/@file"), "retained absent incoming file has an explicit removal control")
	clear(dialog, "asset/skybox/@file", true)
	check(dialog.amendments_snapshot() == {"asset/skybox/@file":null} and not dialog.get_ok_button().disabled,
		"explicit retained-source correction enables only a complete valid candidate")
	check(dialog.clear_controls["asset/skybox/@file"].text.contains("file"), "the corrected final field remains visible in the dialog")
	check(base.matches_author_snapshot(before) and incoming.matches_author_snapshot(original),
		"choosing and correcting do not mutate live or incoming author data")
	dialog.confirmed.emit()
	check(submitted.size() == 1 and submitted[0].choices == choices
		and submitted[0].amendments == {"asset/skybox/@file":null}, "normal dialog confirmation emits exactly the chosen value-only payload")
	check(dialog.busy and dialog.get_ok_button().disabled, "submitted dialog blocks duplicate approval during full candidate validation")
	dialog.confirmed.emit()
	check(submitted.size() == 1, "a validation wait cannot submit the operation twice")
	var dialog_size: Vector2i = dialog.size
	var rejection := "Native candidate rejected for this operation" + "\nAdditional diagnostic detail.".repeat(48)
	dialog.set_validation_error(rejection)
	await plugin.get_tree().process_frame
	await plugin.get_tree().process_frame
	check(not dialog.busy and is_instance_valid(feedback) and feedback.text == rejection,
		"native refusal leaves explicit choices available with complete error feedback")
	if DisplayServer.get_name() != "headless":
		var feedback_scroll := feedback.get_parent() as ScrollContainer if is_instance_valid(feedback) else null
		check(dialog.size == dialog_size and feedback_scroll != null
			and feedback_scroll.get_v_scroll_bar().max_value > feedback_scroll.get_v_scroll_bar().page,
			"long validation feedback scrolls without enlarging the comparison")
	clear(dialog, "asset/skybox/@file", false)
	check(dialog.get_ok_button().disabled and dialog.amendments_snapshot().is_empty(),
		"reselecting the retained field exposes its original semantic mode error again")
	clear(dialog, "asset/skybox/@file", true)
	check(not dialog.get_ok_button().disabled and dialog.choices_snapshot() == choices,
		"a source repair preserves every unrelated explicit conflict choice")
	dialog.close_requested.emit()
	dialog.canceled.emit()
	check(cancelled.size() == 1 and not dialog.visible, "close/cancel delivers one terminal cancel and hides the comparison")
	dialog.queue_free()
	await plugin.get_tree().process_frame

	var no_conflict := F.source("mode_amendment", "dialog_no_conflict")
	var plan: Dictionary = Merge.plan(base, no_conflict.design, {"group_id":"mode_only"})
	var correction := Dialog.new()
	plugin.get_editor_interface().get_base_control().add_child(correction)
	correction.present(plan)
	check(correction.choice_controls.is_empty() and correction.clear_controls.has("asset/skybox/@file"),
		"mode correction dialog exists even with no original conflict rows")
	check(correction.get_ok_button().disabled, "no-conflict invalid source mode cannot bypass approval validation")
	clear(correction, "asset/skybox/@file", true)
	check(not correction.get_ok_button().disabled, "an explicit clear resolves no-original-conflict mode correction")
	correction.close_without_cancel()
	await plugin.get_tree().process_frame
	check(base.matches_author_snapshot(before) and incoming.matches_author_snapshot(original),
		"all dialog close/failure/repair paths preserve the original inputs")
	finish()

func finish() -> void:
	var failed := checks.filter(func(item): return not item.passed).size()
	print("MJCF_IMPORT_DIALOG_RESULT ", JSON.stringify({"checks":checks, "failed":failed}))
	plugin.get_tree().quit(1 if failed else 0)
