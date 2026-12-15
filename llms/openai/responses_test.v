module openai

import context
import json2
import net.http
import langchainv.httputil
import langchainv.llms
import langchainv.schema

struct ResponsesFakeState {
mut:
	requests  []httputil.Request
	responses []httputil.Response
}

struct ResponsesFakeClient {
	state &ResponsesFakeState
}

struct ResponsesStreamCapture {
mut:
	value string
}

struct ResponsesReasoningCapture {
mut:
	reasoning string
	output    string
}

fn (client ResponsesFakeClient) do(mut _ctx context.Context, request httputil.Request) !httputil.Response {
	mut state := client.state
	state.requests << request
	if state.responses.len == 0 {
		return error('no fake response configured')
	}
	index := state.requests.len - 1
	if index >= state.responses.len {
		return state.responses[state.responses.len - 1]
	}
	return state.responses[index]
}

fn (client ResponsesFakeClient) do_stream(mut ctx context.Context, request httputil.Request, handler httputil.StreamHandler) !httputil.Response {
	mut state := client.state
	state.requests << request
	if state.responses.len == 0 {
		return error('no fake response configured')
	}
	index := state.requests.len - 1
	response := if index >= state.responses.len {
		state.responses[state.responses.len - 1]
	} else {
		state.responses[index]
	}
	body := response.body.bytes()
	mut offset := 0
	for offset < body.len {
		end := if offset + 11 < body.len { offset + 11 } else { body.len }
		handler(mut ctx, body[offset..end])!
		offset = end
	}
	return response
}

fn new_responses_fixture_client(bodies []string, status int) (Client, &ResponsesFakeState) {
	mut responses := []httputil.Response{cap: bodies.len}
	for body in bodies {
		responses << httputil.Response{
			status_code: status
			headers:     http.Header{}
			body:        body
		}
	}
	mut state := &ResponsesFakeState{
		responses: responses
	}
	client := new_client_with_options('test-secret', ResponsesFakeClient{
		state: state
	}, Options{
		api:      .responses
		base_url: 'https://openai.test/v1'
		model:    'gpt-test'
	}) or { panic(err) }
	return client, state
}

fn new_responses_format_client(format ResponseFormat, body string) (Client, &ResponsesFakeState) {
	mut state := &ResponsesFakeState{
		responses: [httputil.Response{
			status_code: 200
			headers:     http.Header{}
			body:        body
		}]
	}
	client := new_client_with_options('test-secret', ResponsesFakeClient{
		state: state
	}, Options{
		api:             .responses
		base_url:        'https://openai.test/v1'
		model:           'gpt-test'
		response_format: format
	}) or { panic(err) }
	return client, state
}

fn responses_sse(events []string) string {
	return events.join('\n\n') + '\n\n'
}

fn responses_json_schema_format() ResponseFormat {
	schema_definition := json2.decode[map[string]json2.Any]('{"type":"object","properties":{"answer":{"type":"string"}},"required":["answer"]}', json2.DecoderOptions{}) or {
		panic(err)
	}
	return ResponseFormat{
		kind:        'json_schema'
		json_schema: JSONSchemaResponseFormat{
			name:        'answer'
			description: 'A short answer'
			schema:      schema_definition
			strict:      true
		}
	}
}

fn test_responses_generates_text_and_maps_usage() {
	mut ctx := context.background()
	client, state := new_responses_fixture_client([
		r'{"id":"resp_1","status":"completed","output":[{"type":"message","id":"msg_1","role":"assistant","status":"completed","content":[{"type":"output_text","text":"hello"}]}],"usage":{"input_tokens":3,"output_tokens":2,"total_tokens":5,"output_tokens_details":{"reasoning_tokens":1}}}',
	], 200)
	response := client.generate_content(mut ctx, [
		schema.text_message(.system, 'be brief'),
		schema.text_message(.human, 'hi'),
	], llms.CallOptions{
		max_tokens: 32
	}) or { panic(err) }
	assert response.choices.len == 1
	assert response.choices[0].content == 'hello'
	assert response.choices[0].stop_reason == 'stop'
	assert (response.choices[0].generation_info['response_id'] or { json2.Any('') }).str() == 'resp_1'
	assert response.usage.prompt_tokens == 3
	assert response.usage.completion_tokens == 2
	assert response.usage.total_tokens == 5
	assert state.requests.len == 1
	assert state.requests[0].url == 'https://openai.test/v1/responses'
	assert (state.requests[0].headers['Authorization'] or { '' }) == 'Bearer test-secret'
	body := state.requests[0].body
	assert body.contains('"instructions":"be brief"')
	assert body.contains('"input_text"')
	assert body.contains('"max_output_tokens":32')
	assert !body.contains('"messages"')
}

fn test_responses_encodes_function_tools_and_tool_choice() {
	mut ctx := context.background()
	client, state := new_responses_fixture_client([
		r'{"id":"resp_2","status":"completed","output":[{"type":"message","id":"msg_2","role":"assistant","content":[{"type":"output_text","text":"ready"}]}],"usage":{}}',
	], 200)
	client.generate_content(mut ctx, [schema.text_message(.human, 'use lookup')], llms.CallOptions{
		tools:       [schema.ToolDefinition{
			name:        'lookup'
			description: 'Look up a value'
			parameters:  json2.Any(map[string]json2.Any{})
		}]
		tool_choice: schema.ToolChoice{
			mode: 'required'
		}
	}) or { panic(err) }
	body := state.requests[0].body
	assert body.contains('"type":"function"')
	assert body.contains('"name":"lookup"')
	assert body.contains('"description":"Look up a value"')
	assert body.contains('"tool_choice":"required"')
}

fn test_responses_encodes_json_schema_text_format() {
	mut ctx := context.background()
	client, state := new_responses_format_client(responses_json_schema_format(), r'{"id":"resp_3","status":"completed","output":[{"type":"message","id":"msg_3","role":"assistant","content":[{"type":"output_text","text":"{}"}]}],"usage":{}}')
	client.generate_content(mut ctx, [schema.text_message(.human, 'answer')], llms.CallOptions{}) or {
		panic(err)
	}
	body := state.requests[0].body
	assert body.contains('"text":{"format":')
	assert body.contains('"type":"json_schema"')
	assert body.contains('"name":"answer"')
	assert body.contains('"description":"A short answer"')
	assert body.contains('"strict":true')
}

fn test_responses_parses_tool_calls() {
	mut ctx := context.background()
	client, _ := new_responses_fixture_client([
		r'{"id":"resp_4","status":"completed","output":[{"type":"function_call","id":"fc_1","call_id":"call_1","name":"lookup","arguments":"{\"q\":\"v\"}"}],"usage":{}}',
	], 200)
	response := client.generate_content(mut ctx, [schema.text_message(.human, 'lookup')], llms.CallOptions{}) or {
		panic(err)
	}
	assert response.choices[0].tool_calls.len == 1
	assert response.choices[0].tool_calls[0].id == 'call_1'
	assert response.choices[0].tool_calls[0].function_call.name == 'lookup'
	assert response.choices[0].tool_calls[0].function_call.arguments == '{"q":"v"}'
	assert response.choices[0].stop_reason == 'tool_calls'
}

fn test_responses_replays_reasoning_items_across_turns() {
	mut ctx := context.background()
	client, state := new_responses_fixture_client([
		r'{"id":"resp_5","status":"completed","output":[{"type":"reasoning","id":"rs_1","summary":[{"type":"summary_text","text":"plan"}],"encrypted_content":"opaque"},{"type":"message","id":"msg_5","role":"assistant","content":[{"type":"output_text","text":"answer"}]},{"type":"function_call","id":"fc_5","call_id":"call_5","name":"lookup","arguments":"{\"q\":\"v\"}"}],"usage":{"input_tokens":5,"output_tokens":3,"total_tokens":8}}',
		r'{"id":"resp_6","status":"completed","output":[{"type":"message","id":"msg_6","role":"assistant","content":[{"type":"output_text","text":"done"}]}],"usage":{}}',
	], 200)
	first := client.generate_content(mut ctx, [schema.text_message(.human, 'lookup')], llms.CallOptions{}) or {
		panic(err)
	}
	assert first.choices[0].reasoning == 'plan'
	assert first.choices[0].parts.len == 4
	thinking := first.choices[0].parts[0]
	assert thinking is schema.ThinkingPart
	if thinking is schema.ThinkingPart {
		assert thinking.text == 'plan'
		assert thinking.signature == 'rs_1'
	}
	redacted := first.choices[0].parts[1]
	assert redacted is schema.RedactedThinkingPart
	if redacted is schema.RedactedThinkingPart {
		assert redacted.data == 'opaque'
	}
	assistant := first.assistant_message()
	tool_message := schema.Message{
		role:  .tool
		parts: [
			schema.ContentPart(schema.ToolResult{
				call_id: 'call_5'
				name:    'lookup'
				content: 'result'
			}),
		]
	}
	client.generate_content(mut ctx, [assistant, tool_message, schema.text_message(.human, 'continue')], llms.CallOptions{}) or {
		panic(err)
	}
	body := state.requests[1].body
	assert body.contains('"type":"reasoning"')
	assert body.contains('"id":"rs_1"')
	assert body.contains('"type":"summary_text"')
	assert body.contains('"text":"plan"')
	assert body.contains('"encrypted_content":"opaque"')
	assert body.contains('"type":"function_call"')
	assert body.contains('"call_id":"call_5"')
	assert body.contains('"type":"function_call_output"')
	assert body.contains('"output":"result"')
}

fn test_responses_streams_text_and_maps_usage() {
	mut ctx := context.background()
	body := responses_sse([
		r'data: {"type":"response.created","response":{"id":"resp_s1","status":"in_progress","output":[]}}',
		r'data: {"type":"response.output_text.delta","delta":"hel"}',
		r'data: {"type":"response.output_text.delta","delta":"lo"}',
		r'data: {"type":"response.completed","response":{"id":"resp_s1","status":"completed","output":[{"type":"message","id":"msg_s1","role":"assistant","content":[{"type":"output_text","text":"hello"}]}],"usage":{"input_tokens":2,"output_tokens":2,"total_tokens":4}}}',
	])
	client, state := new_responses_fixture_client([body], 200)
	mut streamed := &ResponsesStreamCapture{}
	stream := llms.StreamFunc(fn [mut streamed] (mut _ context.Context, chunk []u8) ! {
		streamed.value += chunk.bytestr()
	})
	response := client.generate_content(mut ctx, [schema.text_message(.human, 'hi')], llms.CallOptions{
		streaming_func: stream
	}) or { panic(err) }
	assert streamed.value == 'hello'
	assert response.choices[0].content == 'hello'
	assert response.choices[0].stop_reason == 'stop'
	assert response.usage.total_tokens == 4
	assert state.requests[0].headers['Accept'] == 'text/event-stream'
	assert state.requests[0].body.contains('"stream":true')
}

fn test_responses_streams_reasoning_and_reassembles_tool_arguments() {
	mut ctx := context.background()
	body := responses_sse([
		r'data: {"type":"response.output_item.added","output_index":0,"item":{"type":"reasoning","id":"rs_s1"}}',
		r'data: {"type":"response.reasoning_summary_text.delta","delta":"plan"}',
		r'data: {"type":"response.output_item.done","output_index":0,"item":{"type":"reasoning","id":"rs_s1","summary":[{"type":"summary_text","text":"plan"}]}}',
		r'data: {"type":"response.output_item.added","output_index":1,"item":{"type":"function_call","id":"fc_s1","call_id":"call_s1","name":"lookup"}}',
		r'data: {"type":"response.function_call_arguments.delta","output_index":1,"delta":"{\"q\":"}',
		r'data: {"type":"response.function_call_arguments.delta","output_index":1,"delta":"\"v\"}"}',
		r'data: {"type":"response.completed","response":{"id":"resp_s2","status":"completed","output":[],"usage":{"input_tokens":4,"output_tokens":3,"total_tokens":7}}}',
	])
	client, _ := new_responses_fixture_client([body], 200)
	mut capture := &ResponsesReasoningCapture{}
	reasoning_stream := llms.ReasoningStreamFunc(fn [mut capture] (mut _ context.Context, reasoning []u8, output []u8) ! {
		capture.reasoning += reasoning.bytestr()
		capture.output += output.bytestr()
	})
	response := client.generate_content(mut ctx, [schema.text_message(.human, 'lookup')], llms.CallOptions{
		streaming_reasoning_func: reasoning_stream
	}) or { panic(err) }
	assert capture.reasoning == 'plan'
	assert response.choices[0].reasoning == 'plan'
	assert response.choices[0].tool_calls.len == 1
	assert response.choices[0].tool_calls[0].id == 'call_s1'
	assert response.choices[0].tool_calls[0].function_call.name == 'lookup'
	assert response.choices[0].tool_calls[0].function_call.arguments == '{"q":"v"}'
	assert response.choices[0].stop_reason == 'tool_calls'
	assert response.usage.total_tokens == 7
	thinking := response.choices[0].parts[0]
	assert thinking is schema.ThinkingPart
	if thinking is schema.ThinkingPart {
		assert thinking.signature == 'rs_s1'
	}
}

fn test_responses_stream_decodes_final_reasoning_item() {
	mut ctx := context.background()
	body := responses_sse([
		r'data: {"type":"response.reasoning_summary_text.delta","delta":"deep"}',
		r'data: {"type":"response.completed","response":{"id":"resp_s3","status":"completed","output":[{"type":"reasoning","id":"rs_s3","summary":[{"type":"summary_text","text":"deep"}],"encrypted_content":"hidden"},{"type":"message","id":"msg_s3","role":"assistant","content":[{"type":"output_text","text":"done"}]}],"usage":{"input_tokens":1,"output_tokens":1,"total_tokens":2}}}',
	])
	client, _ := new_responses_fixture_client([body], 200)
	response := client.generate_content(mut ctx, [schema.text_message(.human, 'think')], llms.CallOptions{
		streaming_func: llms.StreamFunc(fn (mut _ context.Context, _ []u8) ! {})
	}) or { panic(err) }
	assert response.choices[0].content == 'done'
	assert response.choices[0].reasoning == 'deep'
	assert response.choices[0].parts.len == 3
	assert response.choices[0].parts[0] is schema.ThinkingPart
	assert response.choices[0].parts[1] is schema.RedactedThinkingPart
}

fn test_responses_does_not_return_provider_error_body() {
	mut ctx := context.background()
	client, _ := new_responses_fixture_client([r'{"error":"contains sensitive provider detail"}'], 429)
	client.generate_content(mut ctx, [schema.text_message(.human, 'hi')], llms.CallOptions{}) or {
		assert err.msg() == 'OpenAI Responses request returned HTTP 429'
		assert !err.msg().contains('sensitive')
		return
	}
	assert false, 'expected HTTP status error'
}

fn test_responses_reports_structured_error_without_message_leak() {
	mut ctx := context.background()
	client, _ := new_responses_fixture_client([
		r'{"id":"resp_err","status":"failed","error":{"code":"server_error","message":"sensitive detail"},"output":[],"usage":{}}',
	], 200)
	client.generate_content(mut ctx, [schema.text_message(.human, 'hi')], llms.CallOptions{}) or {
		assert err.msg().contains('server_error')
		assert !err.msg().contains('sensitive')
		return
	}
	assert false, 'expected Responses API error'
}

fn test_responses_rejects_malformed_payloads() {
	mut ctx := context.background()
	for body in [
		r'{"output":"not-an-array"}',
		r'not json at all',
		r'{"status":"completed","output":[{"type":"web_search_call"}],"usage":{}}',
		r'{"status":"completed","output":[{"type":"message","content":[{"type":"unsupported","text":"x"}]}],"usage":{}}',
	] {
		client, _ := new_responses_fixture_client([body], 200)
		client.generate_content(mut ctx, [schema.text_message(.human, 'hi')], llms.CallOptions{}) or {
			continue
		}
		assert false, 'expected malformed Responses payload to fail'
	}
}

fn test_responses_stream_rejects_malformed_events() {
	mut ctx := context.background()
	for body in [
		responses_sse([r'data: {"type":"response.output_text.delta"']),
		responses_sse([r'data: {"type":"response.failed","response":{"id":"resp_f","status":"failed"}}']),
		responses_sse([r'data: {"type":"error","code":"rate_limit_exceeded","message":"slow down"}']),
	] {
		client, _ := new_responses_fixture_client([body], 200)
		client.generate_content(mut ctx, [schema.text_message(.human, 'hi')], llms.CallOptions{
			streaming_func: llms.StreamFunc(fn (mut _ context.Context, _ []u8) ! {})
		}) or {
			continue
		}
		assert false, 'expected malformed Responses stream event to fail'
	}
}

fn test_responses_rejects_unsupported_options_before_network() {
	mut ctx := context.background()
	for options in [
		llms.CallOptions{ stop_words: ['stop'] },
		llms.CallOptions{ n: 2 },
		llms.CallOptions{ presence_penalty: 0.5 },
		llms.CallOptions{ seed: 7 },
	] {
		client, state := new_responses_fixture_client([r'{"id":"resp_x","status":"completed","output":[],"usage":{}}'], 200)
		client.generate_content(mut ctx, [schema.text_message(.human, 'hi')], options) or {
			assert state.requests.len == 0
			continue
		}
		assert false, 'expected unsupported Responses option to fail'
	}
}

fn test_responses_sends_typed_provider_options() {
	mut ctx := context.background()
	client, state := new_responses_fixture_client([
		r'{"id":"resp_p","status":"completed","output":[{"type":"message","id":"msg_p","role":"assistant","content":[{"type":"output_text","text":"ok"}]}],"usage":{}}',
	], 200)
	mut options := llms.CallOptions{}
	options.provider_options['user'] = json2.Any('end-user-42')
	options.provider_options['parallel_tool_calls'] = json2.Any(false)
	options.provider_options['service_tier'] = json2.Any('flex')
	client.generate_content(mut ctx, [schema.text_message(.human, 'hi')], options) or {
		panic(err)
	}
	body := state.requests[0].body
	assert body.contains('"user":"end-user-42"')
	assert body.contains('"parallel_tool_calls":false')
	assert body.contains('"service_tier":"flex"')
}

fn test_responses_encodes_image_input() {
	mut ctx := context.background()
	client, state := new_responses_fixture_client([
		r'{"id":"resp_i","status":"completed","output":[{"type":"message","id":"msg_i","role":"assistant","content":[{"type":"output_text","text":"seen"}]}],"usage":{}}',
	], 200)
	message := schema.Message{
		role:  .human
		parts: [
			schema.ContentPart(schema.TextPart{ text: 'describe' }),
			schema.ContentPart(schema.ImageURLPart{
				url:    'https://example.test/image.png'
				detail: 'low'
			}),
		]
	}
	client.generate_content(mut ctx, [message], llms.CallOptions{}) or { panic(err) }
	body := state.requests[0].body
	assert body.contains('"type":"input_image"')
	assert body.contains('"image_url":"https://example.test/image.png"')
	assert body.contains('"detail":"low"')
}

fn test_responses_rejects_non_string_metadata() {
	mut ctx := context.background()
	client, state := new_responses_fixture_client([r'{"id":"resp_m","status":"completed","output":[],"usage":{}}'], 200)
	mut options := llms.CallOptions{}
	options.metadata['count'] = json2.Any(3)
	client.generate_content(mut ctx, [schema.text_message(.human, 'hi')], options) or {
		assert err.msg().contains('metadata')
		assert state.requests.len == 0
		return
	}
	assert false, 'expected non-string metadata to fail'
}
