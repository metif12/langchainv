// Package outputparser defines a typed JSON response parser.
module outputparser

import json2

const default_defined_max_depth = 16
const default_defined_max_schema_nodes = 256
const default_defined_max_input_bytes = 262144

// DefinedLimits bounds schema generation and JSON decoding for Defined.
// The zero value of each field selects its default.
pub struct DefinedLimits {
pub:
	// max_depth bounds nested containers and structs in both the generated
	// schema and the parsed JSON.
	max_depth int = default_defined_max_depth
	// max_schema_nodes bounds the number of type nodes in the generated schema.
	max_schema_nodes int = default_defined_max_schema_nodes
	// max_input_bytes bounds the fenced JSON payload passed to parse.
	max_input_bytes int = default_defined_max_input_bytes
}

// Defined creates schema-guided prompts and parses JSON into a concrete V
// struct type. Because its parse result is T, it is intentionally separate
// from the type-erased Parser interface.
pub struct Defined[T] {
	schema string
	limits DefinedLimits
}

// new_defined derives a prompt schema from a non-empty struct value using the
// default limits.
pub fn new_defined[T](source T) !Defined[T] {
	return new_defined_with_limits(source, DefinedLimits{})
}

// new_defined_with_limits derives a prompt schema from a non-empty struct
// value and applies explicit limits to schema generation and parsing.
// Primitive fields, primitive options, slices/maps/fixed arrays of supported
// types, optional and nested containers, enums, nested structs, and optional
// nested structs are supported. Unsupported field types return an error rather
// than silently producing an inaccurate schema.
pub fn new_defined_with_limits[T](source T, limits DefinedLimits) !Defined[T] {
	$if T !is $struct {
		return error('defined parser expects a struct, got ${T.name}')
	}
	normalized := limits.normalized()!
	mut field_count := 0
	$for field in T.fields {
		field_count++
	}
	if field_count == 0 {
		return error('defined parser source struct has no fields')
	}
	mut state := DefinedSchemaState{
		limits: normalized
	}
	schema := defined_struct_schema(source, '_Root', 0, mut state)!
	return Defined[T]{
		schema: schema
		limits: normalized
	}
}

fn (limits DefinedLimits) normalized() !DefinedLimits {
	if limits.max_depth < 0 || limits.max_schema_nodes < 0 || limits.max_input_bytes < 0 {
		return error('defined parser limits must not be negative')
	}
	return DefinedLimits{
		max_depth:        if limits.max_depth == 0 {
			default_defined_max_depth
		} else {
			limits.max_depth
		}
		max_schema_nodes: if limits.max_schema_nodes == 0 {
			default_defined_max_schema_nodes
		} else {
			limits.max_schema_nodes
		}
		max_input_bytes:  if limits.max_input_bytes == 0 {
			default_defined_max_input_bytes
		} else {
			limits.max_input_bytes
		}
	}
}

// parse requires a JSON code fence and decodes its contents into T.
pub fn (parser Defined[T]) parse(text string) !T {
	opening := '```json'
	closing := '```'
	if !text.starts_with(opening) || !text.ends_with(closing)
		|| text.len < opening.len + closing.len {
		return error('input text should start with ${opening} and end with ${closing}')
	}
	json_text := text[opening.len..text.len - closing.len].trim_space()
	limits := parser.limits.normalized()!
	if json_text.len > limits.max_input_bytes {
		return error('generated JSON exceeds the ${limits.max_input_bytes} byte limit')
	}
	nesting_depth := json_nesting_depth(json_text)
	if nesting_depth > limits.max_depth {
		return error('generated JSON nesting depth ${nesting_depth} exceeds the limit of ${limits.max_depth}')
	}
	return json2.decode[T](json_text, json2.DecoderOptions{}) or {
		return error('could not parse generated JSON: ${err}')
	}
}

// format_instructions returns the generated interface schema.
pub fn (parser Defined[T]) format_instructions() string {
	return 'Your output should be in JSON, structured according to this schema:\n```json\n${parser.schema}\n```'
}

// type_name identifies this parser.
pub fn (_ Defined[T]) type_name() string {
	return 'defined_parser'
}

fn json_nesting_depth(text string) int {
	mut depth := 0
	mut max_depth := 0
	mut in_string := false
	mut escaped := false
	for ch in text {
		if in_string {
			if escaped {
				escaped = false
			} else if ch == `\\` {
				escaped = true
			} else if ch == `"` {
				in_string = false
			}
			continue
		}
		match ch {
			`"` {
				in_string = true
			}
			`{`, `[` {
				depth++
				if depth > max_depth {
					max_depth = depth
				}
			}
			`}`, `]` {
				if depth > 0 {
					depth--
				}
			}
			else {}
		}
	}
	return max_depth
}

struct DefinedSchemaState {
	limits DefinedLimits
mut:
	nodes int
}

struct DefinedTypeSchema {
	expr           string
	nested_schemas []string
	is_option      bool
}

fn defined_type_schema[T](value T, name string, depth int, mut state DefinedSchemaState) !DefinedTypeSchema {
	if depth > state.limits.max_depth {
		return error('defined parser schema exceeds the maximum depth of ${state.limits.max_depth} at ${name}')
	}
	state.nodes++
	if state.nodes > state.limits.max_schema_nodes {
		return error('defined parser schema exceeds the maximum of ${state.limits.max_schema_nodes} schema nodes')
	}
	$if T is $option {
		inner := defined_type_schema($zero(typeof(value).payload_type), name, depth + 1, mut state)!
		return DefinedTypeSchema{
			expr:           '${inner.expr} | null'
			nested_schemas: inner.nested_schemas
			is_option:      true
		}
	} $else $if T is $array {
		element := defined_type_schema($zero(typeof(value).element_type), name, depth + 1, mut state)!
		expr := if element.is_option { '(${element.expr})[]' } else { '${element.expr}[]' }
		return DefinedTypeSchema{
			expr:           expr
			nested_schemas: element.nested_schemas
		}
	} $else $if T is $map {
		if typeof(value).key_type != typeof[string]().idx {
			return error('maps must use string keys')
		}
		map_value := defined_type_schema($zero(typeof(value).value_type), name, depth + 1, mut state)!
		return DefinedTypeSchema{
			expr:           'Record<string, ${map_value.expr}>'
			nested_schemas: map_value.nested_schemas
		}
	} $else $if T is $struct {
		nested := defined_struct_schema(value, name, depth + 1, mut state)!
		return DefinedTypeSchema{
			expr:           name
			nested_schemas: [nested]
		}
	} $else $if T is string {
		return DefinedTypeSchema{
			expr: 'string'
		}
	} $else $if T is bool {
		return DefinedTypeSchema{
			expr: 'boolean'
		}
	} $else $if T is $int || T is $float {
		return DefinedTypeSchema{
			expr: 'number'
		}
	} $else $if T is $enum {
		return DefinedTypeSchema{
			expr: 'number'
		}
	} $else {
		return error('unsupported type at schema path ${name}; supported types are strings, booleans, numbers, enums, structs, and bounded options, slices, fixed arrays, and string-keyed maps of them')
	}
}

fn defined_struct_schema[T](source T, name string, depth int, mut state DefinedSchemaState) !string {
	$if T !is $struct {
		return error('nested defined parser schema expects a struct, got ${T.name}')
	}
	mut fields := []string{}
	mut nested_schemas := []string{}
	$for field in T.fields {
		mut field_name := field.name
		mut description := ''
		for attribute in field.attrs {
			if key, value := attribute.split_once(':') {
				clean_value := value.trim_space().trim('"\'')
				match key.trim_space() {
					'json' {
						json_name := clean_value.all_before(',').trim_space()
						if json_name == '-' {
							field_name = ''
						} else if json_name != '' {
							field_name = json_name
						}
					}
					'describe' {
						description = clean_value
					}
					else {}
				}
			} else if attribute == 'skip' {
				field_name = ''
			}
		}
		if field_name != '' {
			field_schema := defined_type_schema(source.$(field.name), '${name}_${field.name.capitalize()}', depth + 1, mut state)!
			mut line := '\t"${field_name}": ${field_schema.expr};'
			if description != '' {
				line += ' // ${description}'
			}
			fields << line
			nested_schemas << field_schema.nested_schemas
		}
	}
	if fields.len == 0 {
		return error('defined parser source struct ${T.name} has no supported fields')
	}
	mut definition := 'interface ${name} {\n${fields.join('\n')}\n}'
	if nested_schemas.len > 0 {
		definition += '\n' + nested_schemas.join('\n')
	}
	return definition
}
