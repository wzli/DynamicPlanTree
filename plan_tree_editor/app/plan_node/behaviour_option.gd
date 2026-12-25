extends OptionButton


func _ready():
	update_schema()


func set_behaviour(name):
	for i in get_item_count():
		if get_item_text(i) == name:
			select(i)
			return


func update_schema():
	var prev_selected = get_item_text(selected) if selected >= 0 else ""
	var behaviours = Global.schema["BehaviourEnum"]["ENUM"]
	clear()
	for behaviour in behaviours.values():
		for name in behaviour:
			add_item(name)
			if name == prev_selected:
				select(get_item_count() - 1)
	if selected == -1 and get_item_count() > 0:
		select(0)
