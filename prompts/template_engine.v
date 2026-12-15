// Bounded template engine behind Template: Jinja-style pipelines, filters,
// if/elif/else and for statements, plus their Go-template equivalents.
module prompts

import json2
import strings

// max_template_nesting bounds nested if/for blocks accepted by the parser.
const max_template_nesting = 32

// max_rendered_prompt_bytes bounds the rendered output of one template.
const max_rendered_prompt_bytes = 1_048_576

// template_filter_names lists the filters the bounded engine implements.
const template_filter_names = ['upper', 'lower', 'trim', 'capitalize', 'length', 'join', 'default',
	'replace']!

enum TemplateTokenKind {
	text
	expression
	if_block
	elif_block
	else_block
	endif_block
	for_block
	endfor_block
	go_end
}

struct TemplateOperand {
	is_variable bool
	go_dot      bool
	name        string
	literal     json2.Any
}

struct TemplateFilter {
	name string
	args []TemplateOperand
}

struct TemplatePipeline {
	source  TemplateOperand
	filters []TemplateFilter
}

struct TemplateCondition {
	negated bool
	is_else bool
mut:
	has_comparison bool
	comparator     string
	left           TemplatePipeline
	right          TemplatePipeline
}

struct TemplateToken {
	kind      TemplateTokenKind
	text      string
	expr      TemplatePipeline
	condition TemplateCondition
	loop_var  string
	iterable  TemplatePipeline
}

struct TemplateBlockFrame {
	kind TemplateTokenKind
mut:
	saw_else bool
}

struct ExprParser {
	text   string
	format TemplateFormat
mut:
	pos int
}

fn is_identifier_start(c u8) bool {
	return c.is_letter() || c == `_`
}

fn is_identifier_char(c u8) bool {
	return c.is_letter() || c.is_digit() || c == `_`
}

fn is_space_char(c u8) bool {
	return c in [` `, `\t`, `\r`, `\n`]
}

fn trim_trailing_whitespace(text string) string {
	mut end := text.len
	for end > 0 && is_space_char(text[end - 1]) {
		end--
	}
	return text[..end]
}

// find_action_close returns the offset of `close_marker` after `start`,
// ignoring markers inside quoted strings of expressions and statements.
fn find_action_close(template string, start int, close_marker string) ?int {
	if close_marker == '#}' {
		return template[start..].index(close_marker)
	}
	mut quote := u8(0)
	mut escaped := false
	mut i := start
	for i < template.len {
		c := template[i]
		if escaped {
			escaped = false
			i++
			continue
		}
		if quote != 0 {
			if c == `\\` {
				escaped = true
			} else if c == quote {
				quote = 0
			}
			i++
			continue
		}
		if c == `'` || c == `"` {
			quote = c
			i++
			continue
		}
		if c == close_marker[0] && i + 1 < template.len && template[i + 1] == close_marker[1] {
			return i - start
		}
		i++
	}
	return none
}

fn (mut p ExprParser) skip_spaces() {
	for p.pos < p.text.len && is_space_char(p.text[p.pos]) {
		p.pos++
	}
}

fn (mut p ExprParser) parse_identifier() !string {
	if p.pos >= p.text.len || !is_identifier_start(p.text[p.pos]) {
		return error('expected a filter name in template expression')
	}
	start := p.pos
	p.pos++
	for p.pos < p.text.len && is_identifier_char(p.text[p.pos]) {
		p.pos++
	}
	return p.text[start..p.pos]
}

fn (mut p ExprParser) parse_string_literal() !TemplateOperand {
	quote := p.text[p.pos]
	p.pos++
	mut value := ''
	mut chunk_start := p.pos
	for p.pos < p.text.len {
		c := p.text[p.pos]
		if c == quote {
			value += p.text[chunk_start..p.pos]
			p.pos++
			return TemplateOperand{
				literal: json2.Any(value)
			}
		}
		if c == `\\` {
			value += p.text[chunk_start..p.pos]
			p.pos++
			if p.pos >= p.text.len {
				break
			}
			escaped := p.text[p.pos]
			mut escaped_text := ''
			if escaped == `n` {
				escaped_text = '\n'
			} else if escaped == `t` {
				escaped_text = '\t'
			} else if escaped == `r` {
				escaped_text = '\r'
			} else if escaped == `\\` {
				escaped_text = '\\'
			} else if escaped == `'` {
				escaped_text = "'"
			} else if escaped == `"` {
				escaped_text = '"'
			} else {
				return error('unsupported escape sequence in template string')
			}
			value += escaped_text
			p.pos++
			chunk_start = p.pos
			continue
		}
		p.pos++
	}
	return error('unclosed string literal in template expression')
}

fn (mut p ExprParser) parse_number_literal() !TemplateOperand {
	start := p.pos
	if p.text[p.pos] == `-` {
		p.pos++
	}
	digit_start := p.pos
	for p.pos < p.text.len && p.text[p.pos].is_digit() {
		p.pos++
	}
	if p.pos == digit_start {
		return error('invalid number literal in template expression')
	}
	mut is_float := false
	if p.pos + 1 < p.text.len && p.text[p.pos] == `.` && p.text[p.pos + 1].is_digit() {
		is_float = true
		p.pos++
		for p.pos < p.text.len && p.text[p.pos].is_digit() {
			p.pos++
		}
	}
	raw := p.text[start..p.pos]
	if raw.len > 20 {
		return error('number literal is too long in template expression')
	}
	if is_float {
		return TemplateOperand{
			literal: json2.Any(raw.f64())
		}
	}
	return TemplateOperand{
		literal: json2.Any(raw.int())
	}
}

fn (mut p ExprParser) parse_operand() !TemplateOperand {
	p.skip_spaces()
	if p.pos >= p.text.len {
		return error('expected a value in template expression')
	}
	c := p.text[p.pos]
	if c == `'` || c == `"` {
		return p.parse_string_literal()
	}
	if c == `.` && p.format == .go_template {
		p.pos++
		start := p.pos
		for p.pos < p.text.len && is_identifier_char(p.text[p.pos]) {
			p.pos++
		}
		name := p.text[start..p.pos]
		if name.len == 0 {
			return TemplateOperand{
				is_variable: true
				go_dot:      true
				name:        '.'
			}
		}
		validate_variable(name)!
		return TemplateOperand{
			is_variable: true
			go_dot:      true
			name:        name
		}
	}
	if c == `-` || c.is_digit() {
		return p.parse_number_literal()
	}
	if is_identifier_start(c) {
		start := p.pos
		for p.pos < p.text.len && is_identifier_char(p.text[p.pos]) {
			p.pos++
		}
		word := p.text[start..p.pos]
		if word == 'true' {
			return TemplateOperand{
				literal: json2.Any(true)
			}
		}
		if word == 'false' {
			return TemplateOperand{
				literal: json2.Any(false)
			}
		}
		if word == 'none' || word == 'null' {
			return TemplateOperand{
				literal: json2.Any(json2.Null{})
			}
		}
		validate_variable(word)!
		return TemplateOperand{
			is_variable: true
			name:        word
		}
	}
	return error('unexpected `${c.ascii_str()}` in template expression')
}

fn (mut p ExprParser) parse_pipeline() !TemplatePipeline {
	source := p.parse_operand()!
	if p.format == .go_template && source.is_variable && !source.go_dot {
		return error('Go template actions must name a variable like {{ .name }}')
	}
	mut filters := []TemplateFilter{}
	p.skip_spaces()
	for p.pos < p.text.len && p.text[p.pos] == `|` {
		p.pos++
		p.skip_spaces()
		name := p.parse_identifier()!
		if name !in template_filter_names {
			return error('unsupported template filter `${name}`')
		}
		mut args := []TemplateOperand{}
		if p.format == .jinja2 {
			p.skip_spaces()
			if p.pos < p.text.len && p.text[p.pos] == `(` {
				p.pos++
				for {
					p.skip_spaces()
					if p.pos < p.text.len && p.text[p.pos] == `)` {
						p.pos++
						break
					}
					args << p.parse_operand()!
					p.skip_spaces()
					if p.pos < p.text.len && p.text[p.pos] == `,` {
						p.pos++
						continue
					}
					if p.pos < p.text.len && p.text[p.pos] == `)` {
						p.pos++
						break
					}
					return error('expected `,` or `)` in filter arguments')
				}
			}
		} else {
			// Go filter arguments are space-separated operands up to the next `|`.
			for {
				p.skip_spaces()
				if p.pos >= p.text.len || p.text[p.pos] == `|` {
					break
				}
				args << p.parse_operand()!
			}
		}
		filters << TemplateFilter{
			name: name
			args: args
		}
		p.skip_spaces()
	}
	if p.pos < p.text.len {
		remaining := p.text[p.pos..].trim_space()
		preview := if remaining.len > 40 { remaining[..40] + '...' } else { remaining }
		return error('unexpected `${preview}` in template expression')
	}
	return TemplatePipeline{
		source:  source
		filters: filters
	}
}

fn find_comparator(text string) (int, string) {
	mut quote := u8(0)
	mut escaped := false
	mut depth := 0
	mut i := 0
	for i < text.len {
		c := text[i]
		if escaped {
			escaped = false
			i++
			continue
		}
		if quote != 0 {
			if c == `\\` {
				escaped = true
			} else if c == quote {
				quote = 0
			}
			i++
			continue
		}
		if c == `'` || c == `"` {
			quote = c
			i++
			continue
		}
		if c == `(` {
			depth++
			i++
			continue
		}
		if c == `)` {
			if depth > 0 {
				depth--
			}
			i++
			continue
		}
		if depth == 0 && c == `=` && i + 1 < text.len && text[i + 1] == `=` {
			return i, '=='
		}
		if depth == 0 && c == `!` && i + 1 < text.len && text[i + 1] == `=` {
			return i, '!='
		}
		i++
	}
	return -1, ''
}

fn parse_condition(text string, format TemplateFormat) !TemplateCondition {
	mut body := text.trim_space()
	if body.len == 0 {
		return error('template condition cannot be empty')
	}
	mut negated := false
	if body == 'not' || body.starts_with('not ') {
		negated = true
		body = body[3..].trim_space()
		if body.len == 0 {
			return error('template condition cannot be empty')
		}
	}
	mut condition := TemplateCondition{
		negated: negated
	}
	op_index, comparator := find_comparator(body)
	if op_index >= 0 {
		condition.has_comparison = true
		condition.comparator = comparator
		left_text := body[..op_index].trim_space()
		right_text := body[op_index + comparator.len..].trim_space()
		if left_text.len == 0 || right_text.len == 0 {
			return error('template comparison needs a value on both sides')
		}
		mut left_parser := ExprParser{
			text:   left_text
			format: format
		}
		condition.left = left_parser.parse_pipeline()!
		mut right_parser := ExprParser{
			text:   right_text
			format: format
		}
		condition.right = right_parser.parse_pipeline()!
	} else {
		mut parser := ExprParser{
			text:   body
			format: format
		}
		condition.left = parser.parse_pipeline()!
	}
	return condition
}

fn parse_jinja_statement(inner string) !TemplateToken {
	words := inner.split_by_space()
	if words.len == 0 {
		return error('empty Jinja statement')
	}
	keyword := words[0]
	rest := inner[keyword.len..].trim_space()
	if keyword == 'if' {
		return TemplateToken{
			kind:      .if_block
			condition: parse_condition(rest, .jinja2)!
		}
	}
	if keyword == 'elif' {
		return TemplateToken{
			kind:      .elif_block
			condition: parse_condition(rest, .jinja2)!
		}
	}
	if keyword == 'else' {
		if rest.len > 0 {
			return error('Jinja else statements take no expression')
		}
		return TemplateToken{
			kind: .else_block
		}
	}
	if keyword == 'endif' {
		if rest.len > 0 {
			return error('Jinja endif statements take no expression')
		}
		return TemplateToken{
			kind: .endif_block
		}
	}
	if keyword == 'endfor' {
		if rest.len > 0 {
			return error('Jinja endfor statements take no expression')
		}
		return TemplateToken{
			kind: .endfor_block
		}
	}
	if keyword == 'for' {
		in_index := rest.index(' in ') or {
			return error('Jinja for statements must be `for name in expression`')
		}
		var_name := rest[..in_index].trim_space()
		iterable_text := rest[in_index + 4..].trim_space()
		validate_variable(var_name)!
		if iterable_text.len == 0 {
			return error('Jinja for statements need an iterable expression')
		}
		mut parser := ExprParser{
			text:   iterable_text
			format: .jinja2
		}
		iterable := parser.parse_pipeline()!
		return TemplateToken{
			kind:     .for_block
			loop_var: var_name
			iterable: iterable
		}
	}
	return error('unsupported Jinja statement `${keyword}`')
}

fn parse_go_action(inner string) !TemplateToken {
	if inner == 'if' || inner.starts_with('if ') {
		return TemplateToken{
			kind:      .if_block
			condition: parse_condition(inner[2..], .go_template)!
		}
	}
	if inner.starts_with('else if ') {
		return TemplateToken{
			kind:      .elif_block
			condition: parse_condition(inner[8..], .go_template)!
		}
	}
	if inner == 'else' {
		return TemplateToken{
			kind: .else_block
		}
	}
	if inner == 'end' {
		return TemplateToken{
			kind: .go_end
		}
	}
	if inner == 'range' || inner.starts_with('range ') {
		range_text := inner[5..].trim_space()
		if range_text.starts_with('$') {
			return error('Go range declarations are not supported; use {{ range .items }}')
		}
		mut parser := ExprParser{
			text:   range_text
			format: .go_template
		}
		iterable := parser.parse_pipeline()!
		return TemplateToken{
			kind:     .for_block
			loop_var: '.'
			iterable: iterable
		}
	}
	for keyword in ['with', 'template', 'define', 'block'] {
		if inner == keyword || inner.starts_with(keyword + ' ') {
			return error('unsupported Go template action `${keyword}`')
		}
	}
	if inner.starts_with('$') {
		return error('Go template variable declarations are not supported')
	}
	mut parser := ExprParser{
		text:   inner
		format: .go_template
	}
	pipeline := parser.parse_pipeline()!
	return TemplateToken{
		kind: .expression
		expr: pipeline
	}
}

fn parse_template_tokens(template string, format TemplateFormat) ![]TemplateToken {
	mut tokens := []TemplateToken{}
	mut index := 0
	mut text_start := 0
	for index < template.len {
		mut close_marker := ''
		if template[index..].starts_with('{{') {
			close_marker = '}}'
		} else if format == .jinja2 && template[index..].starts_with('{%') {
			close_marker = '%}'
		} else if format == .jinja2 && template[index..].starts_with('{#') {
			close_marker = '#}'
		} else {
			index++
			continue
		}
		relative_close := find_action_close(template, index + 2, close_marker) or {
			if close_marker == '}}' {
				return error('unclosed template action')
			}
			return error('unclosed Jinja tag')
		}
		inner_end := index + 2 + relative_close
		raw_inner := template[index + 2..inner_end]
		mut inner := raw_inner
		mut trim_left := false
		mut trim_right := false
		if inner.starts_with('-') {
			trim_left = true
			inner = inner[1..]
		}
		if inner.ends_with('-') {
			trim_right = true
			inner = inner[..inner.len - 1]
		}
		mut text := template[text_start..index]
		if trim_left {
			text = trim_trailing_whitespace(text)
		}
		if text.len > 0 {
			tokens << TemplateToken{
				kind: .text
				text: text
			}
		}
		index = inner_end + 2
		if trim_right {
			for index < template.len && is_space_char(template[index]) {
				index++
			}
		}
		text_start = index
		if close_marker == '#}' {
			continue
		}
		trimmed := inner.trim_space()
		if close_marker == '%}' {
			tokens << parse_jinja_statement(trimmed)!
			continue
		}
		if format == .go_template {
			tokens << parse_go_action(trimmed)!
			continue
		}
		mut parser := ExprParser{
			text:   trimmed
			format: format
		}
		pipeline := parser.parse_pipeline()!
		tokens << TemplateToken{
			kind: .expression
			expr: pipeline
		}
	}
	if text_start < template.len {
		tokens << TemplateToken{
			kind: .text
			text: template[text_start..]
		}
	}
	return tokens
}

fn validate_template_blocks(tokens []TemplateToken) ! {
	mut stack := []TemplateBlockFrame{}
	for token in tokens {
		match token.kind {
			.if_block, .for_block {
				if stack.len >= max_template_nesting {
					return error('template nesting exceeds ${max_template_nesting} blocks')
				}
				stack << TemplateBlockFrame{
					kind: token.kind
				}
			}
			.elif_block {
				if stack.len == 0 || stack.last().kind != .if_block {
					return error('unexpected template elif without an open if')
				}
				if stack.last().saw_else {
					return error('template elif cannot follow else')
				}
			}
			.else_block {
				if stack.len == 0 || stack.last().kind != .if_block {
					return error('unexpected template else without an open if')
				}
				if stack.last().saw_else {
					return error('duplicate template else')
				}
				stack[stack.len - 1].saw_else = true
			}
			.endif_block {
				if stack.len == 0 || stack.last().kind != .if_block {
					return error('unexpected Jinja endif')
				}
				stack.pop()
			}
			.endfor_block {
				if stack.len == 0 || stack.last().kind != .for_block {
					return error('unexpected Jinja endfor')
				}
				stack.pop()
			}
			.go_end {
				if stack.len == 0 {
					return error('unexpected Go template end')
				}
				stack.pop()
			}
			else {}
		}
	}
	if stack.len > 0 {
		if stack.last().kind == .if_block {
			return error('unclosed template if block')
		}
		return error('unclosed template for block')
	}
}

fn find_block_close(tokens []TemplateToken, opener int) !int {
	mut depth := 0
	opener_kind := tokens[opener].kind
	for i := opener + 1; i < tokens.len; i++ {
		match tokens[i].kind {
			.if_block, .for_block {
				depth++
			}
			.endif_block {
				if opener_kind == .if_block && depth == 0 {
					return i
				}
				if depth > 0 {
					depth--
				}
			}
			.endfor_block {
				if opener_kind == .for_block && depth == 0 {
					return i
				}
				if depth > 0 {
					depth--
				}
			}
			.go_end {
				if depth == 0 {
					return i
				}
				depth--
			}
			else {}
		}
	}
	return error('unclosed template block')
}

fn template_value_kind(value json2.Any) string {
	return match value {
		string { 'a string' }
		bool { 'a boolean' }
		[]json2.Any { 'an array' }
		map[string]json2.Any { 'an object' }
		json2.Null { 'null' }
		else { 'a number' }
	}
}

fn template_truthy(value json2.Any) bool {
	return match value {
		bool { value }
		string { value.len > 0 }
		[]json2.Any { value.len > 0 }
		map[string]json2.Any { value.len > 0 }
		json2.Null { false }
		int, i64, i32, i16, i8, u64, u32, u16, u8, f64, f32 { value.f64() != 0 }
		else { true }
	}
}

fn template_values_equal(left json2.Any, right json2.Any) bool {
	match left {
		string {
			match right {
				string { return left == right }
				else { return false }
			}
		}
		bool {
			match right {
				bool { return left == right }
				else { return false }
			}
		}
		json2.Null {
			return right is json2.Null
		}
		[]json2.Any {
			return match right {
				[]json2.Any { left.str() == right.str() }
				else { false }
			}
		}
		map[string]json2.Any {
			return match right {
				map[string]json2.Any { left.str() == right.str() }
				else { false }
			}
		}
		else {
			return match right {
				string, bool, json2.Null, []json2.Any, map[string]json2.Any { false }
				else { left.f64() == right.f64() }
			}
		}
	}
}

fn eval_operand(operand TemplateOperand, scope map[string]json2.Any) !json2.Any {
	if !operand.is_variable {
		return operand.literal
	}
	if operand.name in scope {
		return scope[operand.name] or {
			error('missing prompt value `${operand.name}`')
		}
	}
	return error('missing prompt value `${operand.name}`')
}

fn filter_string_value(filter TemplateFilter, value json2.Any) !string {
	return match value {
		string { value }
		else {
			error('filter `${filter.name}` expects a string, got ${template_value_kind(value)}')
		}
	}
}

fn filter_string_arg(filter TemplateFilter, index int, scope map[string]json2.Any) !string {
	if index >= filter.args.len {
		return error('filter `${filter.name}` is missing a string argument')
	}
	value := eval_operand(filter.args[index], scope)!
	return match value {
		string { value }
		else {
			error('filter `${filter.name}` expects string arguments, got ${template_value_kind(value)}')
		}
	}
}

fn apply_template_filter(filter TemplateFilter, value json2.Any, scope map[string]json2.Any) !json2.Any {
	if filter.name == 'default' {
		if filter.args.len != 1 {
			return error('filter `default` expects exactly one argument')
		}
		fallback := eval_operand(filter.args[0], scope)!
		if value is json2.Null {
			return fallback
		}
		if value is string && value.len == 0 {
			return fallback
		}
		return value
	}
	if filter.name == 'upper' || filter.name == 'lower' || filter.name == 'trim'
		|| filter.name == 'capitalize' {
		if filter.args.len != 0 {
			return error('filter `${filter.name}` takes no arguments')
		}
		text := filter_string_value(filter, value)!
		if filter.name == 'upper' {
			return json2.Any(text.to_upper())
		}
		if filter.name == 'lower' {
			return json2.Any(text.to_lower())
		}
		if filter.name == 'trim' {
			return json2.Any(text.trim_space())
		}
		runes := text.runes()
		if runes.len == 0 {
			return json2.Any('')
		}
		first := runes[0].str().to_upper()
		rest := runes[1..].string().to_lower()
		return json2.Any(first + rest)
	}
	if filter.name == 'length' {
		if filter.args.len != 0 {
			return error('filter `length` takes no arguments')
		}
		return match value {
			string { json2.Any(value.runes().len) }
			[]json2.Any { json2.Any(value.len) }
			map[string]json2.Any { json2.Any(value.len) }
			else {
				error('filter `length` expects a string, an array, or an object, got ${template_value_kind(value)}')
			}
		}
	}
	if filter.name == 'join' {
		if filter.args.len > 1 {
			return error('filter `join` expects at most one separator argument')
		}
		mut separator := ''
		if filter.args.len == 1 {
			separator = filter_string_arg(filter, 0, scope)!
		}
		mut items := []json2.Any{}
		match value {
			[]json2.Any { items = value.clone() }
			else {
				return error('filter `join` expects an array, got ${template_value_kind(value)}')
			}
		}
		mut parts := []string{cap: items.len}
		for item in items {
			parts << item.str()
		}
		return json2.Any(parts.join(separator))
	}
	if filter.name == 'replace' {
		if filter.args.len != 2 {
			return error('filter `replace` expects exactly two arguments')
		}
		text := filter_string_value(filter, value)!
		old := filter_string_arg(filter, 0, scope)!
		if old.len == 0 {
			return error('filter `replace` needs a non-empty search string')
		}
		new := filter_string_arg(filter, 1, scope)!
		return json2.Any(text.replace(old, new))
	}
	return error('unsupported template filter `${filter.name}`')
}

fn eval_pipeline(pipeline TemplatePipeline, scope map[string]json2.Any) !json2.Any {
	mut value := json2.Any(json2.Null{})
	if pipeline.source.is_variable {
		if pipeline.source.name in scope {
			value = scope[pipeline.source.name] or { json2.Any(json2.Null{}) }
		} else if pipeline.filters.len > 0 && pipeline.filters[0].name == 'default' {
			value = json2.Any(json2.Null{})
		} else {
			return error('missing prompt value `${pipeline.source.name}`')
		}
	} else {
		value = pipeline.source.literal
	}
	for filter in pipeline.filters {
		value = apply_template_filter(filter, value, scope)!
	}
	return value
}

fn eval_condition(condition TemplateCondition, scope map[string]json2.Any) !bool {
	if condition.is_else {
		return true
	}
	left_value := eval_pipeline(condition.left, scope)!
	mut result := template_truthy(left_value)
	if condition.has_comparison {
		right_value := eval_pipeline(condition.right, scope)!
		mut equal := template_values_equal(left_value, right_value)
		if condition.comparator == '!=' {
			equal = !equal
		}
		result = equal
	}
	if condition.negated {
		result = !result
	}
	return result
}

fn render_token_range(tokens []TemplateToken, start int, end int, mut scope map[string]json2.Any) !string {
	mut out := strings.new_builder(end - start + 16)
	mut index := start
	for index < end {
		token := tokens[index]
		match token.kind {
			.text {
				out.write_string(token.text)
			}
			.expression {
				value := eval_pipeline(token.expr, scope)!
				out.write_string(value.str())
			}
			.if_block {
				out.write_string(render_if_block(tokens, index, mut scope)!)
				index = find_block_close(tokens, index)!
			}
			.for_block {
				out.write_string(render_for_block(tokens, index, mut scope)!)
				index = find_block_close(tokens, index)!
			}
			else {
				return error('unexpected template block token')
			}
		}
		if out.len > max_rendered_prompt_bytes {
			return error('rendered prompt exceeds ${max_rendered_prompt_bytes} bytes')
		}
		index++
	}
	return out.str()
}

fn render_if_block(tokens []TemplateToken, opener int, mut scope map[string]json2.Any) !string {
	close := find_block_close(tokens, opener)!
	mut branch_condition := tokens[opener].condition
	mut branch_start := opener + 1
	mut depth := 0
	for i := opener + 1; i <= close; i++ {
		match tokens[i].kind {
			.if_block, .for_block {
				depth++
			}
			.endif_block, .endfor_block, .go_end {
				if depth == 0 {
					if branch_condition.is_else || eval_condition(branch_condition, scope)! {
						return render_token_range(tokens, branch_start, i, mut scope)
					}
					return ''
				}
				depth--
			}
			.elif_block {
				if depth == 0 {
					if branch_condition.is_else || eval_condition(branch_condition, scope)! {
						return render_token_range(tokens, branch_start, i, mut scope)
					}
					branch_condition = tokens[i].condition
					branch_start = i + 1
				}
			}
			.else_block {
				if depth == 0 {
					if branch_condition.is_else || eval_condition(branch_condition, scope)! {
						return render_token_range(tokens, branch_start, i, mut scope)
					}
					branch_condition = TemplateCondition{
						is_else: true
					}
					branch_start = i + 1
				}
			}
			else {}
		}
	}
	return error('unclosed template if block')
}

fn render_for_block(tokens []TemplateToken, opener int, mut scope map[string]json2.Any) !string {
	close := find_block_close(tokens, opener)!
	iterable := eval_pipeline(tokens[opener].iterable, scope)!
	mut items := []json2.Any{}
	match iterable {
		[]json2.Any { items = iterable.clone() }
		else {
			return error('template for statements iterate arrays, got ${template_value_kind(iterable)}')
		}
	}
	loop_var := tokens[opener].loop_var
	had_previous := loop_var in scope
	previous := scope[loop_var] or { json2.Any(json2.Null{}) }
	mut out := strings.new_builder(items.len * 8 + 16)
	for item in items {
		scope[loop_var] = item
		out.write_string(render_token_range(tokens, opener + 1, close, mut scope)!)
		if out.len > max_rendered_prompt_bytes {
			return error('rendered prompt exceeds ${max_rendered_prompt_bytes} bytes')
		}
	}
	if had_previous {
		scope[loop_var] = previous
	} else {
		scope.delete(loop_var)
	}
	return out.str()
}

fn render_template_tokens(tokens []TemplateToken, values map[string]json2.Any) !string {
	validate_template_blocks(tokens)!
	mut scope := values.clone()
	return render_token_range(tokens, 0, tokens.len, mut scope)
}

fn collect_pipeline_variables(pipeline TemplatePipeline, bound []string, mut variables []string) {
	if pipeline.source.is_variable && pipeline.source.name !in bound
		&& pipeline.source.name !in variables {
		variables << pipeline.source.name
	}
	for filter in pipeline.filters {
		for arg in filter.args {
			if arg.is_variable && arg.name !in bound && arg.name !in variables {
				variables << arg.name
			}
		}
	}
}

fn collect_condition_variables(condition TemplateCondition, bound []string, mut variables []string) {
	if condition.is_else {
		return
	}
	collect_pipeline_variables(condition.left, bound, mut variables)
	if condition.has_comparison {
		collect_pipeline_variables(condition.right, bound, mut variables)
	}
}

fn collect_template_variables(tokens []TemplateToken, mut variables []string) {
	mut bound := []string{}
	mut block_was_for := []bool{}
	for token in tokens {
		match token.kind {
			.expression {
				collect_pipeline_variables(token.expr, bound, mut variables)
			}
			.if_block, .elif_block {
				collect_condition_variables(token.condition, bound, mut variables)
				if token.kind == .if_block {
					block_was_for << false
				}
			}
			.for_block {
				collect_pipeline_variables(token.iterable, bound, mut variables)
				bound << token.loop_var
				block_was_for << true
			}
			.endif_block, .endfor_block, .go_end {
				if block_was_for.len > 0 {
					was_for := block_was_for.pop()
					if was_for {
						bound.pop()
					}
				}
			}
			else {}
		}
	}
}
