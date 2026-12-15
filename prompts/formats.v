// Package prompts provides string templates in f-string, Go, and Jinja formats.
module prompts

import json2

// TemplateFormat selects the placeholder syntax a Template uses. The f-string
// format is the `{name}` syntax of StringTemplate. The Go format accepts
// `{{ .name }}` actions with optional whitespace-trim markers. The Jinja
// format accepts `{{ name }}` actions, `{% if %}`/`{% for %}` statements, and
// `{# #}` comments.
pub enum TemplateFormat {
	f_string
	go_template
	jinja2
}

// Template renders named values using the syntax chosen by its format.
// Both alternate formats support pipelines such as `{{ name | upper }}` and a
// bounded filter set (upper, lower, trim, capitalize, length, join, default,
// replace). The Jinja format supports `if`/`elif`/`else` and `for` statements;
// the Go format supports `{{ if }}`/`{{ else }}`/`{{ range }}`/`{{ end }}`.
// Field access, tests, macros, includes, and other template features are not
// supported and fail with an error.
pub struct Template {
pub:
	template string
	format   TemplateFormat = .f_string
}

// input_variables lists the variables a template references, in first-seen
// order and without duplicates. Loop variables are excluded because the
// template binds them itself.
pub fn (template Template) input_variables() ![]string {
	if template.format == .f_string {
		return StringTemplate{
			template: template.template
		}.input_variables()
	}
	tokens := parse_template_tokens(template.template, template.format)!
	validate_template_blocks(tokens)!
	mut variables := []string{}
	collect_template_variables(tokens, mut variables)
	return variables
}

// format renders the template and fails if a required value is missing or the
// template uses syntax outside the supported subset.
pub fn (template Template) format(values map[string]json2.Any) !string {
	if template.format == .f_string {
		return StringTemplate{
			template: template.template
		}.format(values)
	}
	tokens := parse_template_tokens(template.template, template.format)!
	return render_template_tokens(tokens, values)
}
