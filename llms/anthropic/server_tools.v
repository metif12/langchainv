// Server-side tool definitions for the Anthropic Messages API.
module anthropic

import json2

const max_server_tool_definitions = 16
const max_server_tool_domains = 100
const max_server_tool_domain_bytes = 255
const max_server_tool_uses = 100
const max_server_tool_content_tokens = 1000000
const max_server_tool_display_px = 8192

// ServerToolKind identifies an Anthropic server-executed tool that can be
// declared on a Messages request.
pub enum ServerToolKind {
	web_search
	web_fetch
	code_execution
	computer
}

// ServerToolUserLocation carries an approximate caller location for web search.
pub struct ServerToolUserLocation {
pub:
	city     string
	region   string
	country  string
	timezone string
}

// ServerToolDefinition configures one Anthropic server tool. Only the fields
// that apply to `kind` are encoded; the client validates the combination
// before sending a request.
pub struct ServerToolDefinition {
pub:
	kind               ServerToolKind
	max_uses           int
	allowed_domains    []string
	blocked_domains    []string
	user_location      ?ServerToolUserLocation
	citations          bool
	max_content_tokens int
	display_width_px   int
	display_height_px  int
	display_number     int
}

struct ServerToolWire {
	family    string
	name      string
	tool_type string
}

struct ParsedServerTool {
	wire ServerToolWire
	tool map[string]json2.Any
}

// provider_option encodes the definition as one element of
// `CallOptions.provider_options['server_tools']`.
pub fn (definition ServerToolDefinition) provider_option() json2.Any {
	wire := server_tool_wire(definition.kind)
	mut tool := map[string]json2.Any{
		'type': json2.Any(wire.tool_type)
		'name': json2.Any(wire.name)
	}
	match definition.kind {
		.web_search {
			if definition.max_uses > 0 {
				tool['max_uses'] = json2.Any(definition.max_uses)
			}
			add_server_tool_domains(mut tool, definition.allowed_domains,
				definition.blocked_domains)
			if location := definition.user_location {
				mut encoded := map[string]json2.Any{
					'type': json2.Any('approximate')
				}
				if location.city != '' {
					encoded['city'] = json2.Any(location.city)
				}
				if location.region != '' {
					encoded['region'] = json2.Any(location.region)
				}
				if location.country != '' {
					encoded['country'] = json2.Any(location.country)
				}
				if location.timezone != '' {
					encoded['timezone'] = json2.Any(location.timezone)
				}
				tool['user_location'] = json2.Any(encoded)
			}
		}
		.web_fetch {
			if definition.max_uses > 0 {
				tool['max_uses'] = json2.Any(definition.max_uses)
			}
			add_server_tool_domains(mut tool, definition.allowed_domains,
				definition.blocked_domains)
			if definition.citations {
				tool['citations'] = json2.Any(map[string]json2.Any{
					'enabled': json2.Any(true)
				})
			}
			if definition.max_content_tokens > 0 {
				tool['max_content_tokens'] = json2.Any(definition.max_content_tokens)
			}
		}
		.code_execution {}
		.computer {
			if definition.display_width_px > 0 {
				tool['display_width_px'] = json2.Any(definition.display_width_px)
			}
			if definition.display_height_px > 0 {
				tool['display_height_px'] = json2.Any(definition.display_height_px)
			}
			if definition.display_number > 0 {
				tool['display_number'] = json2.Any(definition.display_number)
			}
		}
	}
	return json2.Any(tool)
}

// server_tools_option encodes typed definitions for
// `CallOptions.provider_options['server_tools']`.
pub fn server_tools_option(definitions []ServerToolDefinition) json2.Any {
	mut tools := []json2.Any{cap: definitions.len}
	for definition in definitions {
		tools << definition.provider_option()
	}
	return json2.Any(tools)
}

fn server_tool_wire(kind ServerToolKind) ServerToolWire {
	return match kind {
		.web_search {
			ServerToolWire{
				family:    'web_search'
				name:      'web_search'
				tool_type: 'web_search_20250305'
			}
		}
		.web_fetch {
			ServerToolWire{
				family:    'web_fetch'
				name:      'web_fetch'
				tool_type: 'web_fetch_20250910'
			}
		}
		.code_execution {
			ServerToolWire{
				family:    'code_execution'
				name:      'code_execution'
				tool_type: 'code_execution_20250522'
			}
		}
		.computer {
			ServerToolWire{
				family:    'computer'
				name:      'computer'
				tool_type: 'computer_20250124'
			}
		}
	}
}

fn add_server_tool_domains(mut tool map[string]json2.Any, allowed []string, blocked []string) {
	if allowed.len > 0 {
		tool['allowed_domains'] = json2.Any(server_tool_string_array(allowed))
	}
	if blocked.len > 0 {
		tool['blocked_domains'] = json2.Any(server_tool_string_array(blocked))
	}
}

fn server_tool_string_array(values []string) []json2.Any {
	mut encoded := []json2.Any{cap: values.len}
	for value in values {
		encoded << json2.Any(value)
	}
	return encoded
}

fn server_tool_names(definitions []json2.Any) []string {
	mut names := []string{cap: definitions.len}
	for definition in definitions {
		if definition is map[string]json2.Any {
			if name := (definition as map[string]json2.Any)['name'] {
				if name is string {
					names << name as string
				}
			}
		}
	}
	return names
}

fn is_date_version(version string) bool {
	if version.len != 8 {
		return false
	}
	for byte in version.bytes() {
		if byte < `0` || byte > `9` {
			return false
		}
	}
	return true
}

fn parse_server_tool_type(tool_type string) !ServerToolWire {
	for family in ['web_search', 'web_fetch', 'code_execution', 'computer'] {
		prefix := family + '_'
		if tool_type.starts_with(prefix) {
			if !is_date_version(tool_type[prefix.len..]) {
				return error('Anthropic server tool type `${tool_type}` must end with an eight-digit date version')
			}
			return ServerToolWire{
				family:    family
				name:      family
				tool_type: tool_type
			}
		}
	}
	return error('Anthropic server tool type `${tool_type}` is not supported')
}

fn parse_server_tools(value json2.Any) ![]json2.Any {
	if value !is []json2.Any {
		return error('Anthropic provider_options server_tools must be an array of tool objects')
	}
	definitions := value as []json2.Any
	if definitions.len == 0 || definitions.len > max_server_tool_definitions {
		return error('Anthropic provider_options server_tools must contain between 1 and ${max_server_tool_definitions} definitions')
	}
	mut names := map[string]bool{}
	mut tools := []json2.Any{cap: definitions.len}
	for definition in definitions {
		parsed := parse_server_tool(definition)!
		if names[parsed.wire.name] {
			return error('Anthropic server tool `${parsed.wire.name}` is declared more than once')
		}
		names[parsed.wire.name] = true
		tools << json2.Any(parsed.tool)
	}
	return tools
}

fn parse_server_tool(value json2.Any) !ParsedServerTool {
	if value !is map[string]json2.Any {
		return error('Anthropic server tool definitions must be objects')
	}
	definition := value as map[string]json2.Any
	type_value := definition['type'] or {
		return error('Anthropic server tool type is required')
	}
	if type_value !is string {
		return error('Anthropic server tool type must be a string')
	}
	wire := parse_server_tool_type(type_value as string)!
	name_value := definition['name'] or {
		return error('Anthropic server tool name is required')
	}
	if name_value !is string || (name_value as string) != wire.name {
		return error('Anthropic server tool name must be `${wire.name}` for type `${wire.tool_type}`')
	}
	mut tool := map[string]json2.Any{
		'type': json2.Any(wire.tool_type)
		'name': json2.Any(wire.name)
	}
	for key, option in definition {
		match key {
			'type', 'name' {}
			'max_uses' {
				if wire.family !in ['web_search', 'web_fetch'] {
					return error('Anthropic server tool `${wire.family}` does not accept max_uses')
				}
				uses := require_server_tool_int(option, 'max_uses')!
				if uses < 1 || uses > max_server_tool_uses {
					return error('Anthropic server tool max_uses must be between 1 and ${max_server_tool_uses}')
				}
				tool['max_uses'] = json2.Any(uses)
			}
			'allowed_domains', 'blocked_domains' {
				if wire.family !in ['web_search', 'web_fetch'] {
					return error('Anthropic server tool `${wire.family}` does not accept ${key}')
				}
				domains := require_server_tool_domains(option, key)!
				tool[key] = json2.Any(server_tool_string_array(domains))
			}
			'user_location' {
				if wire.family != 'web_search' {
					return error('Anthropic server tool `${wire.family}` does not accept user_location')
				}
				tool['user_location'] = parse_server_tool_user_location(option)!
			}
			'citations' {
				if wire.family != 'web_fetch' {
					return error('Anthropic server tool `${wire.family}` does not accept citations')
				}
				tool['citations'] = parse_server_tool_citations(option)!
			}
			'max_content_tokens' {
				if wire.family != 'web_fetch' {
					return error('Anthropic server tool `${wire.family}` does not accept max_content_tokens')
				}
				tokens := require_server_tool_int(option, 'max_content_tokens')!
				if tokens < 1 || tokens > max_server_tool_content_tokens {
					return error('Anthropic server tool max_content_tokens must be between 1 and ${max_server_tool_content_tokens}')
				}
				tool['max_content_tokens'] = json2.Any(tokens)
			}
			'display_width_px', 'display_height_px', 'display_number' {
				if wire.family != 'computer' {
					return error('Anthropic server tool `${wire.family}` does not accept ${key}')
				}
				size := require_server_tool_int(option, key)!
				limit := if key == 'display_number' { 100 } else { max_server_tool_display_px }
				if size < 1 || size > limit {
					return error('Anthropic server tool ${key} must be between 1 and ${limit}')
				}
				tool[key] = json2.Any(size)
			}
			else {
				return error('Anthropic server tool option `${key}` is not supported')
			}
		}
	}
	keys := tool.keys()
	if keys.contains('allowed_domains') && keys.contains('blocked_domains') {
		return error('Anthropic server tool cannot set both allowed_domains and blocked_domains')
	}
	if wire.family == 'computer' {
		if !keys.contains('display_width_px') || !keys.contains('display_height_px') {
			return error('Anthropic computer server tool requires display_width_px and display_height_px')
		}
	}
	return ParsedServerTool{
		wire: wire
		tool: tool
	}
}

fn require_server_tool_int(value json2.Any, name string) !int {
	if !is_integer_value(value) {
		return error('Anthropic server tool ${name} must be an integer')
	}
	return value.int()
}

fn require_server_tool_domains(value json2.Any, name string) ![]string {
	if value !is []json2.Any {
		return error('Anthropic server tool ${name} must be an array of strings')
	}
	entries := value as []json2.Any
	if entries.len == 0 || entries.len > max_server_tool_domains {
		return error('Anthropic server tool ${name} must contain between 1 and ${max_server_tool_domains} domains')
	}
	mut domains := []string{cap: entries.len}
	mut seen := map[string]bool{}
	for entry in entries {
		if entry !is string {
			return error('Anthropic server tool ${name} must be an array of strings')
		}
		domain := entry as string
		if domain.trim_space() == '' || domain.len > max_server_tool_domain_bytes {
			return error('Anthropic server tool ${name} entries must be non-empty and at most ${max_server_tool_domain_bytes} bytes')
		}
		if seen[domain] {
			return error('Anthropic server tool ${name} contains a duplicate domain')
		}
		seen[domain] = true
		domains << domain
	}
	return domains
}

fn parse_server_tool_user_location(value json2.Any) !json2.Any {
	if value !is map[string]json2.Any {
		return error('Anthropic server tool user_location must be an object')
	}
	location := value as map[string]json2.Any
	type_value := location['type'] or {
		return error('Anthropic server tool user_location.type is required')
	}
	if type_value !is string || (type_value as string) != 'approximate' {
		return error('Anthropic server tool user_location.type must be approximate')
	}
	mut encoded := map[string]json2.Any{
		'type': json2.Any('approximate')
	}
	for key, entry in location {
		match key {
			'type' {}
			'city', 'region', 'country', 'timezone' {
				if entry !is string {
					return error('Anthropic server tool user_location.${key} must be a string')
				}
				text := entry as string
				if text.trim_space() == '' || text.len > max_server_tool_domain_bytes {
					return error('Anthropic server tool user_location.${key} must be non-empty and at most ${max_server_tool_domain_bytes} bytes')
				}
				encoded[key] = json2.Any(text)
			}
			else {
				return error('Anthropic server tool user_location.${key} is not supported')
			}
		}
	}
	return json2.Any(encoded)
}

fn parse_server_tool_citations(value json2.Any) !json2.Any {
	if value !is map[string]json2.Any {
		return error('Anthropic server tool citations must be an object')
	}
	settings := value as map[string]json2.Any
	if settings.len != 1 {
		return error('Anthropic server tool citations accepts only enabled')
	}
	enabled := settings['enabled'] or {
		return error('Anthropic server tool citations.enabled is required')
	}
	if enabled !is bool {
		return error('Anthropic server tool citations.enabled must be a boolean')
	}
	return json2.Any(map[string]json2.Any{
		'enabled': json2.Any(enabled as bool)
	})
}
