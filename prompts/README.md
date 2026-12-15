# Prompts

StringTemplate formats {name} placeholders and supports doubled braces for
literal braces. It validates malformed templates and reports missing values.

`Template` adds a format choice on top of the same named values. The
`.f_string` format is the StringTemplate syntax. The `.go_template` format
accepts `{{ .name }}` actions, including `{{-` and `-}}` whitespace-trim
markers. The `.jinja2` format accepts `{{ name }}` variable actions and
`{# comments #}`. Missing values and malformed actions fail with an error.

## Bounded pipelines, filters, and statements

Both alternate formats support pipelines with a fixed filter set:

```text
{{ name | trim | upper }}
{{ items | join(", ") }}
{{ name | default("friend") }}
```

| Filter | Behavior |
|---|---|
| `upper`, `lower`, `trim` | Require a string; change its case or trim surrounding whitespace. |
| `capitalize` | Requires a string; uppercases the first character and lowercases the rest. |
| `length` | Returns the character count of a string or the item count of an array or object. |
| `join(separator)` | Joins an array's rendered items; the separator is optional and defaults to `""`. |
| `default(fallback)` | Replaces a missing variable, `null`, or an empty string. It only sees a missing variable when it is the first filter. |
| `replace(old, new)` | Requires a string; replaces every occurrence of `old` with `new`. |

Jinja templates support `{% if %}`, `{% elif %}`, `{% else %}`, `{% endif %}`,
`{% for name in expression %}` and `{% endfor %}`. Go templates support
`{{ if }}`, `{{ else }}`, `{{ end }}`, and `{{ range .items }}` with
`{{ . }}` bound to the current item inside the range. Conditions accept a
value for truthiness, `not value`, and `value == other` or `value != other`;
values may be variables, quoted strings, integer or decimal numbers, `true`,
`false`, `none`, and `null`.

Truthiness follows Jinja: empty strings, empty arrays and objects, `null`,
`false`, and zero are false; everything else is true. Missing variables are an
error unless a `default` filter is the first filter of the pipeline. `for` and
`range` iterate arrays only.

The subset is deliberately bounded: field access (`user.name`), tests
(`is defined`), macros, includes, `set`, assignments, and comparisons other
than `==`/`!=` are rejected with an error instead of being mis-rendered.
Templates may nest at most 32 blocks and render at most 1 MiB of output.

ChatPromptTemplate combines ordered role-tagged text templates, reports their
unique input variables in first-seen order, and renders schema.Message values.
Chat templates use the f-string syntax. `ChatPromptTemplate` stays
text-only; `MultimodalPromptTemplate` renders text and image URL part
templates into typed message parts. Binary parts are built directly as
`schema.BinaryPart` values, not through string templates.

FewShotPromptTemplate formats fixed string examples between an optional prefix
and suffix. It validates example variables when constructed and renders caller
variables in the prefix/suffix. It can also use an injected ExampleSelector;
the package does not include a built-in selector.
