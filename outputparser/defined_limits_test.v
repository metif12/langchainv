module outputparser

struct LimitFlat {
	values []int
	label  string
}

struct LimitTriple {
	first  int
	second int
	third  int
}

struct LimitNode {
	label    string
	children []LimitNode
}

struct LimitIntMap {
	counts map[int]string
}

fn test_defined_rejects_recursive_schema_at_default_depth() {
	new_defined(LimitNode{}) or {
		assert err.msg().contains('maximum depth')
		return
	}
	assert false, 'expected the recursive schema to exceed the depth limit'
}

fn test_defined_rejects_recursive_schema_at_custom_depth() {
	limits := DefinedLimits{
		max_depth: 3
	}
	new_defined_with_limits(LimitNode{}, limits) or {
		assert err.msg().contains('maximum depth of 3')
		return
	}
	assert false, 'expected the recursive schema to exceed the depth limit'
}

fn test_defined_rejects_schema_beyond_node_limit() {
	limits := DefinedLimits{
		max_schema_nodes: 2
	}
	new_defined_with_limits(LimitTriple{}, limits) or {
		assert err.msg().contains('schema nodes')
		return
	}
	assert false, 'expected the schema to exceed the node limit'
}

fn test_defined_rejects_non_string_map_keys() {
	new_defined(LimitIntMap{}) or {
		assert err.msg().contains('maps must use string keys')
		return
	}
	assert false, 'expected non-string map keys to be rejected'
}

fn test_defined_rejects_negative_limits() {
	new_defined_with_limits(LimitFlat{}, DefinedLimits{
		max_depth: -1
	}) or {
		assert err.msg().contains('must not be negative')
		return
	}
	assert false, 'expected negative limits to be rejected'
}

fn test_defined_zero_limits_select_defaults() {
	parser := new_defined_with_limits(LimitFlat{}, DefinedLimits{
		max_depth:        0
		max_schema_nodes: 0
		max_input_bytes:  0
	}) or {
		panic(err)
	}
	parsed := parser.parse('```json\n{"values":[1,2]}\n```') or { panic(err) }
	assert parsed.values == [1, 2]
}

fn test_defined_rejects_oversized_json() {
	limits := DefinedLimits{
		max_input_bytes: 16
	}
	parser := new_defined_with_limits(LimitFlat{}, limits) or { panic(err) }
	parser.parse('```json\n{"values":[1,2,3]}\n```') or {
		assert err.msg().contains('byte limit')
		return
	}
	assert false, 'expected oversized JSON to be rejected'
}

fn test_defined_rejects_too_deep_json() {
	limits := DefinedLimits{
		max_depth: 2
	}
	parser := new_defined_with_limits(LimitFlat{}, limits) or { panic(err) }
	parser.parse('```json\n{"values":[[1]]}\n```') or {
		assert err.msg().contains('nesting depth')
		return
	}
	assert false, 'expected too deep JSON to be rejected'
}

fn test_defined_accepts_json_at_depth_limit() {
	limits := DefinedLimits{
		max_depth: 2
	}
	parser := new_defined_with_limits(LimitFlat{}, limits) or { panic(err) }
	parsed := parser.parse('```json\n{"values":[1]}\n```') or { panic(err) }
	assert parsed.values == [1]
}

fn test_defined_depth_scan_ignores_brackets_inside_strings() {
	limits := DefinedLimits{
		max_depth: 2
	}
	parser := new_defined_with_limits(LimitFlat{}, limits) or { panic(err) }
	parsed := parser.parse('```json\n{"values":[1],"label":"[[[ not nesting"}\n```') or {
		panic(err)
	}
	assert parsed.values == [1]
}
