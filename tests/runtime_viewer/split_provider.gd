extends Node
## Test provider: help must never allocate a widget; tools close over this World.
@export var extension_key := "split_provider"
@export var malformed_help := false
@export var malformed_tools := false
var help_reads := 0
var widget_builds := 0
var presses := 0
var on_help: Callable
var after_register: Callable
var last_widget: Button
func get_viewer_help() -> Dictionary:
	help_reads+=1
	if on_help.is_valid():on_help.call()
	if malformed_help:return {"title":"Missing key"}
	return {"key":extension_key,"title":"Independent provider","text":"Help from world "+str(get_parent().get_instance_id())+" via "+str(name)}
func register_extras(component: Node) -> String:
	widget_builds+=1
	var button := Button.new()
	last_widget=button
	button.text="Pause this provider's World"
	button.set_meta("provider_world",get_parent().get_instance_id())
	button.pressed.connect(func():
		presses+=1
		get_parent().set_paused(true))
	component.add_extension(extension_key,"Independent provider",button)
	if after_register.is_valid():after_register.call(component)
	return "wrong_key" if malformed_tools else extension_key
