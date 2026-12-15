module outputparser

struct NestedTag {
	label string
}

struct NestedInner {
	tag ?NestedTag
}

struct NestedOuter {
	inner ?NestedInner
}

struct NestedOwner {
	primary       ?NestedTag
	optional_tags ?[]NestedTag
	by_name       ?map[string]NestedTag
	tag_list      []?NestedTag
	tag_map       map[string]?NestedTag
	matrix        [][]NestedTag
	grouped       []map[string]NestedTag
	index         map[string][]NestedTag
	deep          map[string]map[string]NestedTag
	fixed         [2][]NestedTag
	nested        ?NestedOuter
}

fn test_defined_parser_supports_optional_nested_structs_and_deep_containers() {
	parser := new_defined(NestedOwner{}) or { panic(err) }
	instructions := parser.format_instructions()
	assert instructions.contains('"primary": _Root_Primary | null;')
	assert instructions.contains('"optional_tags": _Root_Optional_tags[] | null;')
	assert instructions.contains('"by_name": Record<string, _Root_By_name> | null;')
	assert instructions.contains('"tag_list": (_Root_Tag_list | null)[];')
	assert instructions.contains('"tag_map": Record<string, _Root_Tag_map | null>;')
	assert instructions.contains('"matrix": _Root_Matrix[][];')
	assert instructions.contains('"grouped": Record<string, _Root_Grouped>[];')
	assert instructions.contains('"index": Record<string, _Root_Index[]>;')
	assert instructions.contains('"deep": Record<string, Record<string, _Root_Deep>>;')
	assert instructions.contains('"fixed": _Root_Fixed[][];')
	assert instructions.contains('"nested": _Root_Nested | null;')
	assert instructions.contains('"inner": _Root_Nested_Inner | null;')
	assert instructions.contains('"tag": _Root_Nested_Inner_Tag | null;')
	assert instructions.contains('interface _Root_Primary')
	assert instructions.contains('interface _Root_Nested_Inner_Tag')
	parsed := parser.parse('```json\n{"primary":{"label":"p"},"optional_tags":[{"label":"a"}],"by_name":{"x":{"label":"b"}},"tag_list":[{"label":"c"},null],"tag_map":{"y":null,"z":{"label":"d"}},"matrix":[[{"label":"e"}]],"grouped":[{"g":{"label":"f"}}],"index":{"i":[{"label":"g"}]},"deep":{"outer":{"inner":{"label":"h"}}},"fixed":[[{"label":"i"}],[{"label":"j"}]],"nested":{"inner":{"tag":{"label":"k"}}}}\n```') or {
		panic(err)
	}
	assert (parsed.primary or { panic('expected primary') }).label == 'p'
	optional_tags := parsed.optional_tags or { panic('expected optional_tags') }
	assert optional_tags.len == 1
	assert optional_tags[0].label == 'a'
	by_name := (parsed.by_name or { panic('expected by_name') }).clone()
	assert by_name['x'].label == 'b'
	assert (parsed.tag_list[0] or { panic('expected tag_list value') }).label == 'c'
	assert parsed.tag_list[1] == none
	assert parsed.tag_map['y'] == none
	assert (parsed.tag_map['z'] or { panic('expected tag_map value') }).label == 'd'
	assert parsed.matrix[0][0].label == 'e'
	assert parsed.grouped[0]['g'].label == 'f'
	assert parsed.index['i'][0].label == 'g'
	assert parsed.deep['outer']['inner'].label == 'h'
	assert parsed.fixed[1][0].label == 'j'
	nested := parsed.nested or { panic('expected nested') }
	inner := nested.inner or { panic('expected inner') }
	assert (inner.tag or { panic('expected tag') }).label == 'k'
}

fn test_defined_parser_decodes_null_optional_nested_structs() {
	parser := new_defined(NestedOwner{}) or { panic(err) }
	parsed := parser.parse('```json\n{"primary":null,"optional_tags":null,"by_name":null,"tag_list":[null],"tag_map":{"y":null},"matrix":[],"grouped":[],"index":{},"deep":{},"fixed":[[],[]],"nested":null}\n```') or {
		panic(err)
	}
	assert parsed.primary == none
	assert parsed.optional_tags == none
	assert parsed.by_name == none
	assert parsed.tag_list[0] == none
	assert parsed.tag_map['y'] == none
	assert parsed.nested == none
}
