module anthropic

import context
import net.http
import json2
import langchainv.httputil
import langchainv.llms
import langchainv.schema

struct ServerToolFakeState {
mut:
	requests []httputil.Request
	response httputil.Response
}

struct ServerToolFakeClient {
	state &ServerToolFakeState
}

fn (client ServerToolFakeClient) do(mut _ctx context.Context, request httputil.Request) !httputil.Response {
	mut state := client.state
	state.requests << request
	return state.response
}

fn (client ServerToolFakeClient) do_stream(mut ctx context.Context, request httputil.Request, handler httputil.StreamHandler) !httputil.Response {
	mut state := client.state
	state.requests << request
	body := state.response.body.bytes()
	mut offset := 0
	for offset < body.len {
		end := if offset + 11 < body.len { offset + 11 } else { body.len }
		handler(mut ctx, body[offset..end])!
		offset = end
	}
	return state.response
}

fn new_server_tool_client(body string, status int) (Client, &ServerToolFakeState) {
	mut state := &ServerToolFakeState{
		response: httputil.Response{
			status_code: status
			headers:     http.Header{}
			body:        body
		}
	}
	client := new_client('test-secret', ServerToolFakeClient{
		state: state
	}) or { panic(err) }
	return client, state
}

struct ServerToolStreamCapture {
mut:
	value string
}

fn server_tool_sse_event(name string, data string) string {
	return 'event: ${name}\ndata: ${data}\n\n'
}

fn test_server_tools_encode_with_client_tools() {
	mut ctx := context.background()
	client, state := new_server_tool_client(r'{"content":[{"type":"text","text":"ok"}]}', 200)
	client.generate_content(mut ctx, [schema.text_message(.human, 'search')], llms.CallOptions{
		tools:            [
			schema.ToolDefinition{
				name:       'lookup'
				parameters: json2.Any(map[string]json2.Any{
					'type': json2.Any('object')
				})
			},
		]
		provider_options: {
			'server_tools': server_tools_option([
				ServerToolDefinition{
					kind:            .web_search
					max_uses:        3
					allowed_domains: ['example.com']
					user_location:   ServerToolUserLocation{
						city:    'Buenos Aires'
						country: 'AR'
					}
				},
				ServerToolDefinition{
					kind: .code_execution
				},
			])
		}
	}) or { panic(err) }
	body := state.requests[0].body
	assert body.contains('"name":"lookup"')
	assert body.contains('"type":"web_search_20250305"')
	assert body.contains('"name":"web_search"')
	assert body.contains('"max_uses":3')
	assert body.contains('"allowed_domains":["example.com"]')
	assert body.contains('"type":"approximate"')
	assert body.contains('"city":"Buenos Aires"')
	assert body.contains('"country":"AR"')
	assert body.contains('"type":"code_execution_20250522"')
	assert !body.contains('"server_tools"')
}

fn test_server_tools_encode_web_fetch_and_computer_options() {
	mut ctx := context.background()
	client, state := new_server_tool_client(r'{"content":[{"type":"text","text":"ok"}]}', 200)
	client.generate_content(mut ctx, [schema.text_message(.human, 'browse')], llms.CallOptions{
		provider_options: {
			'server_tools': server_tools_option([
				ServerToolDefinition{
					kind:               .web_fetch
					max_uses:           2
					blocked_domains:    ['private.example']
					citations:          true
					max_content_tokens: 2048
				},
				ServerToolDefinition{
					kind:              .computer
					display_width_px:  1024
					display_height_px: 768
					display_number:    1
				},
			])
		}
	}) or { panic(err) }
	body := state.requests[0].body
	assert body.contains('"type":"web_fetch_20250910"')
	assert body.contains('"blocked_domains":["private.example"]')
	assert body.contains('"citations":{"enabled":true}')
	assert body.contains('"max_content_tokens":2048')
	assert body.contains('"type":"computer_20250124"')
	assert body.contains('"display_width_px":1024')
	assert body.contains('"display_height_px":768')
	assert body.contains('"display_number":1')
}

fn test_server_tools_reject_conflicting_domains_before_network() {
	mut ctx := context.background()
	client, state := new_server_tool_client('{}', 200)
	client.generate_content(mut ctx, [schema.text_message(.human, 'search')], llms.CallOptions{
		provider_options: {
			'server_tools': server_tools_option([
				ServerToolDefinition{
					kind:            .web_search
					allowed_domains: ['example.com']
					blocked_domains: ['other.example']
				},
			])
		}
	}) or {
		assert err.msg().contains('allowed_domains')
		assert state.requests.len == 0
		return
	}
	assert false, 'expected conflicting server tool domains to fail'
}

fn test_server_tools_reject_invalid_max_uses_before_network() {
	mut ctx := context.background()
	client, state := new_server_tool_client('{}', 200)
	client.generate_content(mut ctx, [schema.text_message(.human, 'search')], llms.CallOptions{
		provider_options: {
			'server_tools': server_tools_option([
				ServerToolDefinition{
					kind:     .web_search
					max_uses: 101
				},
			])
		}
	}) or {
		assert err.msg().contains('max_uses')
		assert state.requests.len == 0
		return
	}
	assert false, 'expected an out-of-range max_uses to fail'
}

fn test_server_tools_reject_unknown_raw_option_before_network() {
	mut ctx := context.background()
	client, state := new_server_tool_client('{}', 200)
	client.generate_content(mut ctx, [schema.text_message(.human, 'search')], llms.CallOptions{
		provider_options: {
			'server_tools': json2.Any([
				json2.Any(map[string]json2.Any{
					'type':  json2.Any('web_search_20250305')
					'name':  json2.Any('web_search')
					'bogus': json2.Any(true)
				}),
			])
		}
	}) or {
		assert err.msg().contains('bogus')
		assert state.requests.len == 0
		return
	}
	assert false, 'expected an unknown server tool option to fail'
}

fn test_server_tools_reject_computer_without_display_size() {
	mut ctx := context.background()
	client, state := new_server_tool_client('{}', 200)
	client.generate_content(mut ctx, [schema.text_message(.human, 'click')], llms.CallOptions{
		provider_options: {
			'server_tools': server_tools_option([
				ServerToolDefinition{
					kind: .computer
				},
			])
		}
	}) or {
		assert err.msg().contains('display_width_px')
		assert state.requests.len == 0
		return
	}
	assert false, 'expected computer tool without display size to fail'
}

fn test_server_tools_reject_client_tool_name_collision() {
	mut ctx := context.background()
	client, state := new_server_tool_client('{}', 200)
	client.generate_content(mut ctx, [schema.text_message(.human, 'search')], llms.CallOptions{
		tools:            [
			schema.ToolDefinition{
				name:       'web_search'
				parameters: json2.Any(map[string]json2.Any{})
			},
		]
		provider_options: {
			'server_tools': server_tools_option([
				ServerToolDefinition{
					kind: .web_search
				},
			])
		}
	}) or {
		assert err.msg().contains('client and a server tool')
		assert state.requests.len == 0
		return
	}
	assert false, 'expected duplicate client and server tool names to fail'
}

fn test_server_tools_allow_tool_choice_with_only_server_tools() {
	mut ctx := context.background()
	client, state := new_server_tool_client(r'{"content":[{"type":"text","text":"ok"}]}', 200)
	client.generate_content(mut ctx, [schema.text_message(.human, 'search')], llms.CallOptions{
		tool_choice:      schema.ToolChoice{
			mode: 'auto'
		}
		provider_options: {
			'server_tools': server_tools_option([
				ServerToolDefinition{
					kind: .web_search
				},
			])
		}
	}) or { panic(err) }
	assert state.requests[0].body.contains('"tool_choice":{"type":"auto"}')
}

fn test_server_tools_reject_named_tool_choice_for_server_tool() {
	mut ctx := context.background()
	client, state := new_server_tool_client('{}', 200)
	client.generate_content(mut ctx, [schema.text_message(.human, 'search')], llms.CallOptions{
		tool_choice:      schema.ToolChoice{
			mode: 'tool'
			name: 'web_search'
		}
		provider_options: {
			'server_tools': server_tools_option([
				ServerToolDefinition{
					kind: .web_search
				},
			])
		}
	}) or {
		assert err.msg().contains('tool_choice')
		assert state.requests.len == 0
		return
	}
	assert false, 'expected a named server tool choice to fail'
}

fn test_generate_content_maps_server_tool_use_result_and_citations() {
	mut ctx := context.background()
	body := r'{"content":[{"type":"server_tool_use","id":"srvtoolu_1","name":"web_search","input":{"query":"v lang"}},{"type":"web_search_tool_result","tool_use_id":"srvtoolu_1","content":[{"type":"web_search_result","title":"V language","url":"https://vlang.io","encrypted_content":"enc","page_age":"2 days"}]},{"type":"text","text":"V is a language.","citations":[{"type":"web_search_result_location","url":"https://vlang.io","title":"V language","encrypted_index":"idx","cited_text":"V is a language."}]}],"stop_reason":"end_turn","usage":{"input_tokens":5,"output_tokens":6}}'
	client, _ := new_server_tool_client(body, 200)
	response := client.generate_content(mut ctx, [schema.text_message(.human, 'search')], llms.CallOptions{}) or {
		panic(err)
	}
	choice := response.choices[0]
	assert choice.content == 'V is a language.'
	assert choice.stop_reason == 'end_turn'
	assert choice.tool_calls.len == 0
	assert choice.parts.len == 3
	server_call := choice.parts[0]
	assert server_call is schema.ToolCall
	if server_call is schema.ToolCall {
		assert server_call.call_type == 'server_tool_use'
		assert server_call.id == 'srvtoolu_1'
		assert server_call.function_call.name == 'web_search'
		assert server_call.function_call.arguments.contains('"query":"v lang"')
	}
	server_result := choice.parts[1]
	assert server_result is schema.ToolResult
	if server_result is schema.ToolResult {
		assert server_result.call_id == 'srvtoolu_1'
		assert server_result.name == 'web_search'
		assert server_result.content.contains('"encrypted_content":"enc"')
		assert server_result.content.contains('"page_age":"2 days"')
	}
	citations := choice.generation_info['citations'] or { json2.Any([]json2.Any{}) }
	assert citations is []json2.Any
	if citations is []json2.Any {
		assert citations.len == 1
	}
}

fn test_generate_content_maps_web_fetch_result() {
	mut ctx := context.background()
	body := r'{"content":[{"type":"server_tool_use","id":"srvtoolu_2","name":"web_fetch","input":{"url":"https://example.com"}},{"type":"web_fetch_tool_result","tool_use_id":"srvtoolu_2","content":{"type":"web_fetch_result","url":"https://example.com","retrieved_at":"2025-01-01T00:00:00Z","content":{"type":"document","title":"Example","source":{"type":"text","media_type":"text/plain","data":"hello"}}}}]}'
	client, _ := new_server_tool_client(body, 200)
	response := client.generate_content(mut ctx, [schema.text_message(.human, 'fetch')], llms.CallOptions{}) or {
		panic(err)
	}
	choice := response.choices[0]
	assert choice.parts.len == 2
	result := choice.parts[1]
	assert result is schema.ToolResult
	if result is schema.ToolResult {
		assert result.call_id == 'srvtoolu_2'
		assert result.name == 'web_fetch'
		assert result.content.contains('"type":"web_fetch_result"')
		assert result.content.contains('"data":"hello"')
	}
}

fn test_generate_content_maps_code_execution_result() {
	mut ctx := context.background()
	body := r'{"content":[{"type":"code_execution_tool_result","tool_use_id":"srvtoolu_3","content":{"type":"code_execution_result","stdout":"hi\n","stderr":"","return_code":0,"content":[{"type":"code_execution_output","file_id":"file_1"}]}}]}'
	client, _ := new_server_tool_client(body, 200)
	response := client.generate_content(mut ctx, [schema.text_message(.human, 'run')], llms.CallOptions{}) or {
		panic(err)
	}
	result := response.choices[0].parts[0]
	assert result is schema.ToolResult
	if result is schema.ToolResult {
		assert result.name == 'code_execution'
		assert result.content.contains('"stdout":"hi\\n"')
		assert result.content.contains('"file_id":"file_1"')
	}
}

fn test_generate_content_maps_web_search_error_result() {
	mut ctx := context.background()
	body := r'{"content":[{"type":"web_search_tool_result","tool_use_id":"srvtoolu_1","content":{"type":"web_search_tool_result_error","error_code":"max_uses_exceeded"}}]}'
	client, _ := new_server_tool_client(body, 200)
	response := client.generate_content(mut ctx, [schema.text_message(.human, 'search')], llms.CallOptions{}) or {
		panic(err)
	}
	result := response.choices[0].parts[0]
	assert result is schema.ToolResult
	if result is schema.ToolResult {
		assert result.name == 'web_search'
		assert result.content.contains('"error_code":"max_uses_exceeded"')
	}
}

fn test_generate_content_rejects_server_result_without_tool_use_id() {
	mut ctx := context.background()
	body := r'{"content":[{"type":"web_search_tool_result","content":[]}]}'
	client, _ := new_server_tool_client(body, 200)
	client.generate_content(mut ctx, [schema.text_message(.human, 'search')], llms.CallOptions{}) or {
		assert err.msg().contains('tool_use_id')
		return
	}
	assert false, 'expected a server tool result without tool_use_id to fail'
}

fn test_generate_content_rejects_too_many_web_search_results() {
	mut ctx := context.background()
	mut results := []string{cap: 101}
	for index in 0 .. 101 {
		results << '{"type":"web_search_result","title":"t","url":"https://example.com/${index}"}'
	}
	body := '{"content":[{"type":"web_search_tool_result","tool_use_id":"srvtoolu_1","content":[${results.join(',')}]}]}'
	client, _ := new_server_tool_client(body, 200)
	client.generate_content(mut ctx, [schema.text_message(.human, 'search')], llms.CallOptions{}) or {
		assert err.msg().contains('exceeds 100')
		return
	}
	assert false, 'expected more than 100 web search results to fail'
}

fn test_generate_content_rejects_unknown_citation_type() {
	mut ctx := context.background()
	body := r'{"content":[{"type":"text","text":"hi","citations":[{"type":"bogus_location","cited_text":"hi"}]}]}'
	client, _ := new_server_tool_client(body, 200)
	client.generate_content(mut ctx, [schema.text_message(.human, 'search')], llms.CallOptions{}) or {
		assert err.msg().contains('citation type')
		return
	}
	assert false, 'expected an unknown citation type to fail'
}

fn test_generate_content_rejects_unsupported_server_result_content_type() {
	mut ctx := context.background()
	body := r'{"content":[{"type":"web_fetch_tool_result","tool_use_id":"srvtoolu_2","content":{"type":"bogus_result"}}]}'
	client, _ := new_server_tool_client(body, 200)
	client.generate_content(mut ctx, [schema.text_message(.human, 'fetch')], llms.CallOptions{}) or {
		assert err.msg().contains('content type')
		return
	}
	assert false, 'expected an unsupported server result content type to fail'
}

fn test_generate_content_maps_mixed_client_and_server_tool_use() {
	mut ctx := context.background()
	body := r'{"content":[{"type":"text","text":"checking"},{"type":"server_tool_use","id":"srvtoolu_1","name":"web_search","input":{"query":"v"}},{"type":"web_search_tool_result","tool_use_id":"srvtoolu_1","content":[]},{"type":"tool_use","id":"toolu_1","name":"lookup","input":{"q":"v"}}],"stop_reason":"tool_use"}'
	client, _ := new_server_tool_client(body, 200)
	response := client.generate_content(mut ctx, [schema.text_message(.human, 'search and lookup')], llms.CallOptions{}) or {
		panic(err)
	}
	choice := response.choices[0]
	assert choice.parts.len == 4
	assert choice.tool_calls.len == 1
	assert choice.tool_calls[0].id == 'toolu_1'
	assert choice.tool_calls[0].call_type == 'tool_use'
	server_call := choice.parts[1]
	assert server_call is schema.ToolCall
	if server_call is schema.ToolCall {
		assert server_call.call_type == 'server_tool_use'
	}
}

fn test_generate_content_rejects_invalid_web_search_result_url() {
	mut ctx := context.background()
	body := r'{"content":[{"type":"web_search_tool_result","tool_use_id":"srvtoolu_1","content":[{"type":"web_search_result","title":"t","url":"javascript:alert(1)"}]}]}'
	client, _ := new_server_tool_client(body, 200)
	client.generate_content(mut ctx, [schema.text_message(.human, 'search')], llms.CallOptions{}) or {
		assert err.msg().contains('URL')
		return
	}
	assert false, 'expected an unsafe web search result URL to fail'
}

fn test_generate_content_streams_server_tools_and_citations() {
	mut ctx := context.background()
	body := server_tool_sse_event('message_start',
		r'{"type":"message_start","message":{"usage":{"input_tokens":3}}}') +
		server_tool_sse_event('content_block_start',
			r'{"type":"content_block_start","index":0,"content_block":{"type":"server_tool_use","id":"srvtoolu_1","name":"web_search","input":{}}}') +
		server_tool_sse_event('content_block_delta',
			r'{"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"{\"query\":\"v\"}"}}') +
		server_tool_sse_event('content_block_stop',
			r'{"type":"content_block_stop","index":0}') +
		server_tool_sse_event('content_block_start',
			r'{"type":"content_block_start","index":1,"content_block":{"type":"web_search_tool_result","tool_use_id":"srvtoolu_1","content":[{"type":"web_search_result","title":"V","url":"https://vlang.io"}]}}') +
		server_tool_sse_event('content_block_stop',
			r'{"type":"content_block_stop","index":1}') +
		server_tool_sse_event('content_block_start',
			r'{"type":"content_block_start","index":2,"content_block":{"type":"text","text":""}}') +
		server_tool_sse_event('content_block_delta',
			r'{"type":"content_block_delta","index":2,"delta":{"type":"citations_delta","citation":{"type":"web_search_result_location","url":"https://vlang.io","title":"V","encrypted_index":"idx","cited_text":"V rocks"}}}') +
		server_tool_sse_event('content_block_delta',
			r'{"type":"content_block_delta","index":2,"delta":{"type":"text_delta","text":"V rocks"}}') +
		server_tool_sse_event('content_block_stop',
			r'{"type":"content_block_stop","index":2}') +
		server_tool_sse_event('message_delta',
			r'{"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":7}}') +
		server_tool_sse_event('message_stop', r'{"type":"message_stop"}')
	client, state := new_server_tool_client(body, 200)
	mut streamed := &ServerToolStreamCapture{}
	stream := llms.StreamFunc(fn [mut streamed] (mut _ context.Context, chunk []u8) ! {
		streamed.value += chunk.bytestr()
	})
	response := client.generate_content(mut ctx, [schema.text_message(.human, 'search')], llms.CallOptions{
		streaming_func: stream
	}) or { panic(err) }
	assert streamed.value == 'V rocks'
	choice := response.choices[0]
	assert choice.content == 'V rocks'
	assert choice.parts.len == 3
	server_call := choice.parts[0]
	assert server_call is schema.ToolCall
	if server_call is schema.ToolCall {
		assert server_call.call_type == 'server_tool_use'
		assert server_call.function_call.arguments == '{"query":"v"}'
	}
	server_result := choice.parts[1]
	assert server_result is schema.ToolResult
	if server_result is schema.ToolResult {
		assert server_result.name == 'web_search'
		assert server_result.content.contains('"url":"https://vlang.io"')
	}
	citations := choice.generation_info['citations'] or { json2.Any([]json2.Any{}) }
	assert citations is []json2.Any
	if citations is []json2.Any {
		assert citations.len == 1
	}
	assert state.requests[0].body.contains('"stream":true')
}

fn test_generate_content_rejects_citation_delta_without_block_start() {
	mut ctx := context.background()
	body := server_tool_sse_event('message_start',
		r'{"type":"message_start","message":{"usage":{"input_tokens":3}}}') +
		server_tool_sse_event('content_block_delta',
			r'{"type":"content_block_delta","index":4,"delta":{"type":"citations_delta","citation":{"type":"char_location","cited_text":"x","document_index":0,"start_char_index":0,"end_char_index":1}}}')
	client, _ := new_server_tool_client(body, 200)
	stream := llms.StreamFunc(fn (mut _ context.Context, _ []u8) ! {})
	client.generate_content(mut ctx, [schema.text_message(.human, 'search')], llms.CallOptions{
		streaming_func: stream
	}) or {
		assert err.msg().contains('no matching start event')
		return
	}
	assert false, 'expected a citation delta without a block start to fail'
}

fn test_generate_content_replays_server_tool_blocks() {
	mut ctx := context.background()
	body := r'{"content":[{"type":"server_tool_use","id":"srvtoolu_1","name":"web_search","input":{"query":"v"}},{"type":"web_search_tool_result","tool_use_id":"srvtoolu_1","content":[{"type":"web_search_result","title":"V","url":"https://vlang.io","encrypted_content":"enc"}]},{"type":"text","text":"done"}]}'
	client, _ := new_server_tool_client(body, 200)
	response := client.generate_content(mut ctx, [schema.text_message(.human, 'search')], llms.CallOptions{}) or {
		panic(err)
	}
	assistant := response.assistant_message()
	client2, state2 := new_server_tool_client(r'{"content":[{"type":"text","text":"continued"}]}', 200)
	client2.generate_content(mut ctx, [schema.text_message(.human, 'continue'), assistant], llms.CallOptions{}) or {
		panic(err)
	}
	replayed := state2.requests[0].body
	assert replayed.contains('"type":"server_tool_use"')
	assert replayed.contains('"type":"web_search_tool_result"')
	assert replayed.contains('"tool_use_id":"srvtoolu_1"')
	assert replayed.contains('"encrypted_content":"enc"')
	assert !replayed.contains('"type":"tool_result"')
}

fn test_generate_content_rejects_malformed_server_tool_replay() {
	mut ctx := context.background()
	client, state := new_server_tool_client(r'{"content":[{"type":"text","text":"ok"}]}', 200)
	message := schema.Message{
		role:  .ai
		parts: [
			schema.ContentPart(schema.ToolResult{
				call_id: 'srvtoolu_1'
				name:    'web_search'
				content: '{"type":"web_search_tool_result","tool_use_id":"other","content":[]}'
			}),
		]
	}
	client.generate_content(mut ctx, [message], llms.CallOptions{}) or {
		assert err.msg().contains('tool_use_id')
		assert state.requests.len == 0
		return
	}
	assert false, 'expected a mismatched server tool replay id to fail'
}
