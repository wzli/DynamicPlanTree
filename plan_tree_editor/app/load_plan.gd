extends ConfirmationDialog


func _ready():
	add_button("Reset", false, "reset")
	reset()


func _on_MenuButton_id_pressed(id):
	if id == 1:
		show()


func _confirmed():
	var parsed = JSON.parse($TextEdit.text)
	if parsed.error:
		Global.error_msg(parsed.error_string + " at line " + String(parsed.error_line))
	elif verify(parsed.result):
		Global.update_plan_tree(parsed.result)
		hide()


func _custom_action(action: String):
	if action == "reset":
		reset()


func reset():
	$TextEdit.text = JSON.print(Global.plan_tree, "  ")


func verify(plan):
	if typeof(plan) != TYPE_DICTIONARY:
		Global.error_msg("Plan must be a JSON object.")
		return false
	if not plan.has("name") or typeof(plan["name"]) != TYPE_STRING:
		Global.error_msg("Plan has no valid name.")
		return false
	if not plan.has("behaviour"):
		Global.error_msg(plan["name"] + " plan has no behaviour.")
		return false
	if not plan.has("transitions") or typeof(plan["transitions"]) != TYPE_ARRAY:
		Global.error_msg(plan["name"] + " plan has no transitions vector.")
		return false
	if not plan.has("plans") or typeof(plan["plans"]) != TYPE_ARRAY:
		Global.error_msg(plan["name"] + " plan has no plans vector.")
		return false
	for child in plan["plans"]:
		if not verify(child):
			return false
	return true
