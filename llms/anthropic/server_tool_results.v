// Server-side tool result and citation parsing for the Anthropic Messages API.
module anthropic

import json2
import langchainv.httputil
import langchainv.schema

const max_server_tool_results = 100
const max_server_tool_citations = 100
const max_server_tool_result_bytes = 4 * 1024 * 1024
const max_server_tool_id_bytes = 256
const max_server_tool_name_bytes = 128
const max_server_tool_title_bytes = 1024
const max_server_tool_url_bytes = 8192
const max_server_tool_error_code_bytes = 128
const max_server_tool_page_age_bytes = 128
const max_server_tool_citation_bytes = 1024 * 1024
const max_server_tool_content_type_bytes = 128

fn server_tool_result_name(block_type string) ?string {
	match block_type {
		'web_search_tool_result' {
			return 'web_search'
		}
		'web_fetch_tool_result' {
			return 'web_fetch'
		}
		'code_execution_tool_result' {
			return 'code_execution'
		}
		'bash_code_execution_tool_result' {
			return 'bash_code_execution'
		}
		'text_editor_code_execution_tool_result' {
			return 'text_editor_code_execution'
		}
		else {
			return none
		}
	}
}

fn server_tool_result_block_type(name string) ?string {
	match name {
		'web_search' {
			return 'web_search_tool_result'
		}
		'web_fetch' {
			return 'web_fetch_tool_result'
		}
		'code_execution' {
			return 'code_execution_tool_result'
		}
		'bash_code_execution' {
			return 'bash_code_execution_tool_result'
		}
		'text_editor_code_execution' {
			return 'text_editor_code_execution_tool_result'
		}
		else {
			return none
		}
	}
}

fn bounded_server_tool_string(value json2.Any, field string, limit int) !string {
	if value !is string {
		return error('Anthropic server tool ${field} must be a string')
	}
	text := value as string
	if text.len > limit {
		return error('Anthropic server tool ${field} exceeds ${limit} bytes')
	}
	return text
}

fn optional_server_tool_string(object map[string]json2.Any, field string, limit int) !string {
	value := object[field] or { return '' }
	return bounded_server_tool_string(value, field, limit)
}

fn parse_server_tool_result(block ContentBlock) !schema.ToolResult {
	name := server_tool_result_name(block.block_type) or {
		return error('Anthropic returned an unsupported server tool result `${block.block_type}`')
	}
	if block.tool_use_id.trim_space() == '' || block.tool_use_id.len > max_server_tool_id_bytes {
		return error('Anthropic ${block.block_type} is missing a valid tool_use_id')
	}
	content := normalize_server_tool_result_content(block.block_type, block.content)!
	payload := map[string]json2.Any{
		'type':        json2.Any(block.block_type)
		'tool_use_id': json2.Any(block.tool_use_id)
		'content':     content
	}
	encoded := json2.encode(payload, json2.EncoderOptions{})
	if encoded.len > max_server_tool_result_bytes {
		return error('Anthropic server tool result exceeds the 4 MiB size limit')
	}
	return schema.ToolResult{
		call_id: block.tool_use_id
		name:    name
		content: encoded
	}
}

fn normalize_server_tool_result_content(block_type string, content json2.Any) !json2.Any {
	if block_type == 'web_search_tool_result' {
		return normalize_web_search_content(content)
	}
	if content !is map[string]json2.Any {
		return error('Anthropic ${block_type} content must be an object')
	}
	object := content as map[string]json2.Any
	type_value := object['type'] or {
		return error('Anthropic ${block_type} content.type is required')
	}
	if type_value !is string {
		return error('Anthropic ${block_type} content.type must be a string')
	}
	content_type := type_value as string
	base := block_type.trim_string_right('_tool_result')
	if content_type.len > max_server_tool_content_type_bytes || !content_type.starts_with(base + '_')
		|| (!content_type.ends_with('_result') && !content_type.ends_with('_error')) {
		return error('Anthropic ${block_type} content type `${content_type}` is not supported')
	}
	if url := object['url'] {
		url_text := bounded_server_tool_string(url, 'result URL', max_server_tool_url_bytes)!
		if url_text != '' {
			httputil.validate_url(url_text, '') or {
				return error('Anthropic ${block_type} URL is invalid')
			}
		}
	}
	return content
}

fn normalize_web_search_content(content json2.Any) !json2.Any {
	if content is map[string]json2.Any {
		object := content as map[string]json2.Any
		type_value := object['type'] or {
			return error('Anthropic web search tool result content.type is required')
		}
		if type_value !is string
			|| (type_value as string) != 'web_search_tool_result_error' {
			return error('Anthropic web search tool result must contain results or a web_search_tool_result_error')
		}
		error_code := object['error_code'] or {
			return error('Anthropic web search tool result error_code is required')
		}
		if error_code !is string || (error_code as string).trim_space() == ''
			|| (error_code as string).len > max_server_tool_error_code_bytes {
			return error('Anthropic web search tool result error_code is invalid')
		}
		return json2.Any(map[string]json2.Any{
			'type':       json2.Any('web_search_tool_result_error')
			'error_code': error_code
		})
	}
	if content !is []json2.Any {
		return error('Anthropic web search tool result content must be an array or an error object')
	}
	results := content as []json2.Any
	if results.len > max_server_tool_results {
		return error('Anthropic web search tool result exceeds ${max_server_tool_results} entries')
	}
	mut normalized := []json2.Any{cap: results.len}
	for result in results {
		if result !is map[string]json2.Any {
			return error('Anthropic web search results must be objects')
		}
		object := result as map[string]json2.Any
		type_value := object['type'] or {
			return error('Anthropic web search result type is required')
		}
		if type_value !is string || (type_value as string) != 'web_search_result' {
			return error('Anthropic web search result type must be web_search_result')
		}
		url_value := object['url'] or {
			return error('Anthropic web search result url is required')
		}
		url := bounded_server_tool_string(url_value, 'web search result url', max_server_tool_url_bytes)!
		if url == '' {
			return error('Anthropic web search result url must not be empty')
		}
		httputil.validate_url(url, '') or {
			return error('Anthropic web search result URL is invalid')
		}
		title := optional_server_tool_string(object, 'title', max_server_tool_title_bytes)!
		mut entry := map[string]json2.Any{
			'type':  json2.Any('web_search_result')
			'title': json2.Any(title)
			'url':   json2.Any(url)
		}
		if encrypted := object['encrypted_content'] {
			entry['encrypted_content'] = json2.Any(bounded_server_tool_string(encrypted,
				'web search encrypted_content', max_server_tool_result_bytes)!)
		}
		if page_age := object['page_age'] {
			entry['page_age'] = json2.Any(bounded_server_tool_string(page_age, 'web search page_age',
				max_server_tool_page_age_bytes)!)
		}
		normalized << json2.Any(entry)
	}
	return json2.Any(normalized)
}

fn normalize_citations(citations []json2.Any) ![]json2.Any {
	if citations.len > max_server_tool_citations {
		return error('Anthropic text block exceeds ${max_server_tool_citations} citations')
	}
	mut normalized := []json2.Any{cap: citations.len}
	for citation in citations {
		normalized << normalize_citation(citation)!
	}
	return normalized
}

fn require_citation_int(citation map[string]json2.Any, field string) !int {
	value := citation[field] or {
		return error('Anthropic citation ${field} is required')
	}
	if !is_integer_value(value) || value.int() < 0 {
		return error('Anthropic citation ${field} must be a non-negative integer')
	}
	return value.int()
}

fn normalize_citation(value json2.Any) !json2.Any {
	if value !is map[string]json2.Any {
		return error('Anthropic citations must be objects')
	}
	citation := value as map[string]json2.Any
	type_value := citation['type'] or {
		return error('Anthropic citation type is required')
	}
	if type_value !is string {
		return error('Anthropic citation type must be a string')
	}
	citation_type := type_value as string
	cited_text_value := citation['cited_text'] or {
		return error('Anthropic citation cited_text is required')
	}
	cited_text := bounded_server_tool_string(cited_text_value, 'citation cited_text',
		max_server_tool_citation_bytes)!
	mut normalized := map[string]json2.Any{
		'type':       json2.Any(citation_type)
		'cited_text': json2.Any(cited_text)
	}
	match citation_type {
		'char_location' {
			document_index := require_citation_int(citation, 'document_index')!
			start := require_citation_int(citation, 'start_char_index')!
			end := require_citation_int(citation, 'end_char_index')!
			if end < start {
				return error('Anthropic citation end_char_index must not precede start_char_index')
			}
			normalized['document_index'] = json2.Any(document_index)
			normalized['document_title'] = json2.Any(optional_server_tool_string(citation,
				'document_title', max_server_tool_title_bytes)!)
			normalized['start_char_index'] = json2.Any(start)
			normalized['end_char_index'] = json2.Any(end)
		}
		'page_location' {
			document_index := require_citation_int(citation, 'document_index')!
			start := require_citation_int(citation, 'start_page_number')!
			end := require_citation_int(citation, 'end_page_number')!
			if end < start {
				return error('Anthropic citation end_page_number must not precede start_page_number')
			}
			normalized['document_index'] = json2.Any(document_index)
			normalized['document_title'] = json2.Any(optional_server_tool_string(citation,
				'document_title', max_server_tool_title_bytes)!)
			normalized['start_page_number'] = json2.Any(start)
			normalized['end_page_number'] = json2.Any(end)
		}
		'content_block_location' {
			document_index := require_citation_int(citation, 'document_index')!
			start := require_citation_int(citation, 'start_block_index')!
			end := require_citation_int(citation, 'end_block_index')!
			if end < start {
				return error('Anthropic citation end_block_index must not precede start_block_index')
			}
			normalized['document_index'] = json2.Any(document_index)
			normalized['document_title'] = json2.Any(optional_server_tool_string(citation,
				'document_title', max_server_tool_title_bytes)!)
			normalized['start_block_index'] = json2.Any(start)
			normalized['end_block_index'] = json2.Any(end)
		}
		'web_search_result_location' {
			url := optional_server_tool_string(citation, 'url', max_server_tool_url_bytes)!
			if url == '' {
				return error('Anthropic web search citation url is required')
			}
			httputil.validate_url(url, '') or {
				return error('Anthropic web search citation URL is invalid')
			}
			encrypted_index := optional_server_tool_string(citation, 'encrypted_index',
				max_server_tool_citation_bytes)!
			if encrypted_index == '' {
				return error('Anthropic web search citation encrypted_index is required')
			}
			normalized['url'] = json2.Any(url)
			normalized['title'] = json2.Any(optional_server_tool_string(citation, 'title',
				max_server_tool_title_bytes)!)
			normalized['encrypted_index'] = json2.Any(encrypted_index)
		}
		'search_result_location' {
			search_result_index := require_citation_int(citation, 'search_result_index')!
			start := require_citation_int(citation, 'start_block_index')!
			end := require_citation_int(citation, 'end_block_index')!
			if end < start {
				return error('Anthropic citation end_block_index must not precede start_block_index')
			}
			normalized['source'] = json2.Any(optional_server_tool_string(citation, 'source',
				max_server_tool_title_bytes)!)
			normalized['title'] = json2.Any(optional_server_tool_string(citation, 'title',
				max_server_tool_title_bytes)!)
			normalized['search_result_index'] = json2.Any(search_result_index)
			normalized['start_block_index'] = json2.Any(start)
			normalized['end_block_index'] = json2.Any(end)
		}
		else {
			return error('Anthropic citation type `${citation_type}` is not supported')
		}
	}
	return json2.Any(normalized)
}

fn validate_server_tool_result_replay(part schema.ToolResult) !json2.Any {
	expected_type := server_tool_result_block_type(part.name) or {
		return error('Anthropic server tool result replay requires a server tool name')
	}
	if part.call_id.trim_space() == '' {
		return error('Anthropic server tool result replay requires a call id')
	}
	decoded := json2.decode[json2.Any](part.content, json2.DecoderOptions{}) or {
		return error('Anthropic server tool result replay is not valid JSON')
	}
	if decoded !is map[string]json2.Any {
		return error('Anthropic server tool result replay must be an object')
	}
	block := decoded as map[string]json2.Any
	type_value := block['type'] or {
		return error('Anthropic server tool result replay type is required')
	}
	if type_value !is string || (type_value as string) != expected_type {
		return error('Anthropic server tool result replay type must be `${expected_type}`')
	}
	id_value := block['tool_use_id'] or {
		return error('Anthropic server tool result replay tool_use_id is required')
	}
	if id_value !is string || (id_value as string) != part.call_id {
		return error('Anthropic server tool result replay tool_use_id must match the stored call id')
	}
	content := block['content'] or {
		return error('Anthropic server tool result replay content is required')
	}
	normalized := normalize_server_tool_result_content(expected_type, content)!
	payload := map[string]json2.Any{
		'type':        json2.Any(expected_type)
		'tool_use_id': json2.Any(part.call_id)
		'content':     normalized
	}
	encoded := json2.encode(payload, json2.EncoderOptions{})
	if encoded.len > max_server_tool_result_bytes {
		return error('Anthropic server tool result replay exceeds the 4 MiB size limit')
	}
	return json2.Any(payload)
}
