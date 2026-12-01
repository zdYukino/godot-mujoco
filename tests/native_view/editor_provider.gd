@tool
extends Node
## A real provider whose observable calls must remain zero during editor preview.
var help_reads := 0
var widget_builds := 0

func get_viewer_help() -> Dictionary:
	help_reads+=1
	return {"key":name,"title":name,"text":"Editor provider guard"}

func register_extras(extras: Node) -> String:
	widget_builds+=1
	var widget := Label.new()
	widget.text="Editor provider guard"
	extras.add_extension(str(name),str(name),widget)
	return str(name)
