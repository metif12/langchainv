module prompts

import json2

fn test_template_formats_render_and_list_variables() {
	values := {
		'name':  json2.Any('Ada')
		'count': json2.Any(3)
	}
	f_string := Template{
		template: 'Hello {name}, {count} messages. {{literal}}'
		format:   .f_string
	}
	assert f_string.input_variables() or { panic(err) } == ['name', 'count']
	assert f_string.format(values) or { panic(err) } == 'Hello Ada, 3 messages. {literal}'

	go_template := Template{
		template: 'Hello {{ .name }}, {{.count}} messages.'
		format:   .go_template
	}
	assert go_template.input_variables() or { panic(err) } == ['name', 'count']
	assert go_template.format(values) or { panic(err) } == 'Hello Ada, 3 messages.'

	jinja := Template{
		template: 'Hello {{ name }}, {{count}} messages.'
		format:   .jinja2
	}
	assert jinja.input_variables() or { panic(err) } == ['name', 'count']
	assert jinja.format(values) or { panic(err) } == 'Hello Ada, 3 messages.'
}

fn test_template_go_format_supports_trim_markers() {
	template := Template{
		template: 'Hello {{- .name -}} !'
		format:   .go_template
	}
	rendered := template.format({
		'name': json2.Any('Ada')
	}) or { panic(err) }
	assert rendered == 'HelloAda!'
}

fn test_template_formats_report_missing_values() {
	template := Template{
		template: 'Hello {{ name }}'
		format:   .jinja2
	}
	template.format({}) or {
		assert err.msg().contains('missing prompt value `name`')
		return
	}
	assert false, 'expected a missing value to fail'
}

fn test_template_go_format_rejects_non_variable_actions() {
	template := Template{
		template: 'Today is {{ now }}'
		format:   .go_template
	}
	template.input_variables() or {
		assert err.msg().contains('Go template actions must name a variable')
		return
	}
	assert false, 'expected a non-variable action to fail'
}

fn test_template_jinja_format_rejects_unclosed_actions() {
	template := Template{
		template: 'Hello {{ name '
		format:   .jinja2
	}
	template.format({
		'name': json2.Any('Ada')
	}) or {
		assert err.msg().contains('unclosed')
		return
	}
	assert false, 'expected an unclosed action to fail'
}

fn test_template_jinja_filters_and_pipelines() {
	template := Template{
		template: '{{ name | trim | upper }}|{{ name | trim | lower }}|{{ name | trim | capitalize }}'
		format:   .jinja2
	}
	rendered := template.format({
		'name': json2.Any('  aDa  ')
	}) or { panic(err) }
	assert rendered == 'ADA|ada|Ada'

	values := {
		'items': json2.Any([json2.Any('a'), json2.Any('b'), json2.Any('c')])
	}
	assert Template{
		template: '{{ items | join(", ") }}'
		format:   .jinja2
	}.format(values) or { panic(err) } == 'a, b, c'
	assert Template{
		template: '{{ items | length }}'
		format:   .jinja2
	}.format(values) or { panic(err) } == '3'
	assert Template{
		template: '{{ name | replace("Ada", "Grace") }}'
		format:   .jinja2
	}.format({
		'name': json2.Any('Ada Lovelace')
	}) or { panic(err) } == 'Grace Lovelace'
}

fn test_template_default_filter_handles_missing_and_empty_values() {
	assert Template{
		template: 'Hello {{ name | default("friend") | upper }}'
		format:   .jinja2
	}.format({}) or { panic(err) } == 'Hello FRIEND'
	assert Template{
		template: 'Hello {{ name | default("friend") }}'
		format:   .jinja2
	}.format({
		'name': json2.Any('')
	}) or { panic(err) } == 'Hello friend'
	assert Template{
		template: 'Hello {{ name | default("friend") }}'
		format:   .jinja2
	}.format({
		'name': json2.Any('Ada')
	}) or { panic(err) } == 'Hello Ada'
	// The action close marker inside a filter argument does not end the action.
	assert Template{
		template: '{{ name | default("a }} b") }}'
		format:   .jinja2
	}.format({}) or { panic(err) } == 'a }} b'
}

fn test_template_jinja_if_statements() {
	template := Template{
		template: '{% if name %}Hi {{ name }}{% else %}Bye{% endif %}'
		format:   .jinja2
	}
	assert template.format({
		'name': json2.Any('Ada')
	}) or { panic(err) } == 'Hi Ada'
	assert template.format({
		'name': json2.Any('')
	}) or { panic(err) } == 'Bye'

	graded := Template{
		template: '{% if count == 0 %}none{% elif count == 1 %}one{% else %}many{% endif %}'
		format:   .jinja2
	}
	assert graded.format({
		'count': json2.Any(0)
	}) or { panic(err) } == 'none'
	assert graded.format({
		'count': json2.Any(1)
	}) or { panic(err) } == 'one'
	assert graded.format({
		'count': json2.Any(2)
	}) or { panic(err) } == 'many'

	negated := Template{
		template: '{% if not items %}empty{% endif %}'
		format:   .jinja2
	}
	assert negated.format({
		'items': json2.Any([]json2.Any{})
	}) or { panic(err) } == 'empty'
}

fn test_template_jinja_for_statements() {
	template := Template{
		template: '{% for item in items %}[{{ item }}]{% endfor %}'
		format:   .jinja2
	}
	assert template.format({
		'items': json2.Any([json2.Any('a'), json2.Any('b')])
	}) or { panic(err) } == '[a][b]'
	assert template.format({
		'items': json2.Any([]json2.Any{})
	}) or { panic(err) } == ''

	nested := Template{
		template: '{% for row in rows %}{% for cell in row %}{{ cell }}{% endfor %};{% endfor %}'
		format:   .jinja2
	}
	assert nested.format({
		'rows': json2.Any([json2.Any([json2.Any('a'), json2.Any('b')]), json2.Any([json2.Any('c')])])
	}) or { panic(err) } == 'ab;c;'

	shadowed := Template{
		template: '{% for item in items %}{{ item }}{% endfor %}{{ item }}'
		format:   .jinja2
	}
	assert shadowed.format({
		'items': json2.Any([json2.Any('x')])
		'item':  json2.Any('outer')
	}) or { panic(err) } == 'xouter'
}

fn test_template_go_pipelines_if_and_range() {
	values := {
		'name':  json2.Any('Ada')
		'count': json2.Any(0)
		'items': json2.Any([json2.Any('a'), json2.Any('b')])
	}
	assert Template{
		template: 'Hello {{ .name | upper }}'
		format:   .go_template
	}.format(values) or { panic(err) } == 'Hello ADA'
	assert Template{
		template: '{{ if .name }}Hi {{ .name }}{{ else }}Bye{{ end }}'
		format:   .go_template
	}.format(values) or { panic(err) } == 'Hi Ada'
	assert Template{
		template: '{{ if .count }}some{{ else }}none{{ end }}'
		format:   .go_template
	}.format(values) or { panic(err) } == 'none'
	assert Template{
		template: '{{ range .items }}[{{ . }}]{{ end }}'
		format:   .go_template
	}.format(values) or { panic(err) } == '[a][b]'
	assert Template{
		template: '{{ .items | join "-" }}'
		format:   .go_template
	}.format(values) or { panic(err) } == 'a-b'
}

fn test_template_nested_statements_and_comparisons() {
	template := Template{
		template: '{% for item in items %}{% if item == "skip" %}-{% else %}{{ item | upper }}{% endif %}{% endfor %}'
		format:   .jinja2
	}
	assert template.format({
		'items': json2.Any([json2.Any('a'), json2.Any('skip'), json2.Any('b')])
	}) or { panic(err) } == 'A-B'
}

fn test_template_statements_collect_input_variables() {
	jinja := Template{
		template: '{% if topic %}{{ question | default(fallback) }}{% endif %}{% for item in items %}{{ item }}{% endfor %}'
		format:   .jinja2
	}
	assert jinja.input_variables() or { panic(err) } == ['topic', 'question', 'fallback', 'items']

	go_template := Template{
		template: '{{ if .topic }}{{ .question }}{{ end }}{{ range .items }}{{ . }}{{ end }}'
		format:   .go_template
	}
	assert go_template.input_variables() or { panic(err) } == ['topic', 'question', 'items']
}

fn test_template_jinja_comments_and_trim_markers() {
	assert Template{
		template: 'a {# ignored #} b'
		format:   .jinja2
	}.format({}) or { panic(err) } == 'a  b'
	assert Template{
		template: 'a {{- name -}} b'
		format:   .jinja2
	}.format({
		'name': json2.Any('Ada')
	}) or { panic(err) } == 'aAdab'
	assert Template{
		template: '{%- if name -%} Hi {%- endif -%}'
		format:   .jinja2
	}.format({
		'name': json2.Any('Ada')
	}) or { panic(err) } == 'Hi'
}

fn test_template_rejects_unsupported_syntax() {
	statement := Template{
		template: '{% set x = 1 %}'
		format:   .jinja2
	}
	statement.format({}) or {
		assert err.msg().contains('unsupported Jinja statement `set`')
		return
	}
	assert false, 'expected an unsupported statement to fail'

	filter := Template{
		template: 'Hello {{ name | title }}'
		format:   .jinja2
	}
	filter.format({
		'name': json2.Any('ada')
	}) or {
		assert err.msg().contains('unsupported template filter `title`')
		return
	}
	assert false, 'expected an unsupported filter to fail'

	field := Template{
		template: 'Hello {{ user.name }}'
		format:   .jinja2
	}
	field.format({
		'user': json2.Any('Ada')
	}) or {
		assert err.msg().contains('invalid prompt variable')
		return
	}
	assert false, 'expected field access to fail'

	comparison := Template{
		template: '{% if count > 1 %}many{% endif %}'
		format:   .jinja2
	}
	comparison.format({
		'count': json2.Any(2)
	}) or {
		assert err.msg().contains('unexpected `>`')
		return
	}
	assert false, 'expected an unsupported comparison to fail'

	go_with := Template{
		template: '{{ with .name }}{{ . }}{{ end }}'
		format:   .go_template
	}
	go_with.format({
		'name': json2.Any('Ada')
	}) or {
		assert err.msg().contains('unsupported Go template action `with`')
		return
	}
	assert false, 'expected an unsupported Go action to fail'

	default_without_argument := Template{
		template: '{{ name | default }}'
		format:   .jinja2
	}
	default_without_argument.format({
		'name': json2.Any('Ada')
	}) or {
		assert err.msg().contains('filter `default` expects exactly one argument')
		return
	}
	assert false, 'expected a filter argument error'
}

fn test_template_rejects_unbalanced_blocks() {
	unclosed_if := Template{
		template: '{% if name %}hi'
		format:   .jinja2
	}
	unclosed_if.format({
		'name': json2.Any('Ada')
	}) or {
		assert err.msg().contains('unclosed template if block')
		return
	}
	assert false, 'expected an unclosed if to fail'

	stray_endif := Template{
		template: 'hi{% endif %}'
		format:   .jinja2
	}
	stray_endif.input_variables() or {
		assert err.msg().contains('unexpected Jinja endif')
		return
	}
	assert false, 'expected a stray endif to fail'

	unclosed_for := Template{
		template: '{% for item in items %}{{ item }}'
		format:   .jinja2
	}
	unclosed_for.input_variables() or {
		assert err.msg().contains('unclosed template for block')
		return
	}
	assert false, 'expected an unclosed for to fail'

	mismatched := Template{
		template: '{% if name %}{% endfor %}'
		format:   .jinja2
	}
	mismatched.input_variables() or {
		assert err.msg().contains('unexpected Jinja endfor')
		return
	}
	assert false, 'expected mismatched blocks to fail'

	go_unclosed := Template{
		template: '{{ range .items }}{{ . }}'
		format:   .go_template
	}
	go_unclosed.input_variables() or {
		assert err.msg().contains('unclosed template for block')
		return
	}
	assert false, 'expected an unclosed Go range to fail'
}

fn test_template_rejects_invalid_statement_values() {
	not_array := Template{
		template: '{% for item in items %}{{ item }}{% endfor %}'
		format:   .jinja2
	}
	not_array.format({
		'items': json2.Any('abc')
	}) or {
		assert err.msg().contains('iterate arrays')
		return
	}
	assert false, 'expected a non-array iterable to fail'

	not_string := Template{
		template: '{{ count | upper }}'
		format:   .jinja2
	}
	not_string.format({
		'count': json2.Any(3)
	}) or {
		assert err.msg().contains('expects a string')
		return
	}
	assert false, 'expected a non-string filter value to fail'

	missing := Template{
		template: '{% if absent %}hi{% endif %}'
		format:   .jinja2
	}
	missing.format({}) or {
		assert err.msg().contains('missing prompt value `absent`')
		return
	}
	assert false, 'expected a missing condition value to fail'
}

fn test_template_rejects_unclosed_actions() {
	template := Template{
		template: 'Hello {{ .name '
		format:   .go_template
	}
	template.format({
		'name': json2.Any('Ada')
	}) or {
		assert err.msg().contains('unclosed')
		return
	}
	assert false, 'expected an unclosed action to fail'
}
