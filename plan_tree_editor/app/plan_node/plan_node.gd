extends GraphNode

const U32_MAX := 4294967295

var plan

onready var box = get_child(0).get_child(0)
onready var name_edit = box.get_node("NameEdit")
onready var behaviour = box.get_node("BehaviourOption")
onready var interval = box.get_node("IntervalSpinBox")
onready var active = box.get_node("ActiveButton")


func update_plan(update):
	plan = update
	name_edit.text = plan["name"]
	if typeof(plan.get("behaviour")) == TYPE_DICTIONARY:
		for behaviour_name in plan["behaviour"]:
			behaviour.set_behaviour(behaviour_name)
	interval.value = plan.get("run_interval", 0)
	active.pressed = plan.get("run_countdown", U32_MAX) < U32_MAX
