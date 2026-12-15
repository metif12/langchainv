# OpenAI Chat Completions and Responses API

`openai.Client` implements `llms.Model` and `llms.CompletionModel` using
`POST /v1/chat/completions` by default. Set `Options.api` to `.responses` to
use `POST /v1/responses` instead. Both APIs support text, image URL and bounded
inline image messages, tool/function definitions and results, JSON mode,
usage, and provider tool-call responses. Chat Completions also supports JSON
Schema constrained output through the client's typed `Options.response_format`
configuration. `complete` wraps a prompt as a user message.

Use `new_default_client(api_key)` for the shared bounded HTTP transport, or
inject an `httputil.HTTPClient` with `new_client` for offline tests or a custom
transport. Do not put API keys in source control or use live credentials in
tests. Provider error bodies are omitted from returned status errors.

Set `Options.callbacks` at construction, or assign the client's `callbacks`
field, to receive lifecycle events. The handler gets one
`llm_generate_content_start` before the request, then either
`llm_generate_content_end` with the response or `llm_error` with the returned
error, for streaming and non-streaming calls alike.

Configure a JSON Schema response format once when constructing a client. The
schema must be a non-empty JSON object, and its name must contain 1–64 ASCII
letters, digits, underscores, or hyphens. A configured response format takes
precedence over per-call JSON mode. Request bodies, including streaming
requests, are limited to 8 MiB.

```v
module main

import json2
import langchainv.llms.openai

fn main() {
	schema_definition := json2.decode[map[string]json2.Any]('{"type":"object","properties":{"answer":{"type":"string"}},"required":["answer"],"additionalProperties":false}', json2.DecoderOptions{}) or {
		panic(err)
	}
	options := openai.Options{
		response_format: openai.ResponseFormat{
			kind:        'json_schema'
			json_schema: openai.JSONSchemaResponseFormat{
				name:        'answer'
				description: 'A short answer'
				schema:      schema_definition
				strict:      true
			}
		}
	}
	println(options.model)
}
```

Requests and responses are size-bounded. Streaming requires a transport that
implements `httputil.StreamingHTTPClient`; streamed text, reasoning deltas,
tool-call assembly, and usage are supported. Binary audio, OpenAI built-in
server tools, and remaining provider-specific options are not implemented yet.
Unsupported common generation options fail explicitly instead of being
silently ignored.

The Responses API uses typed input items derived from `schema.Message`:
system messages become `instructions`, user and assistant text becomes message
items, tool calls become `function_call` items, and tool results become
`function_call_output` items. Function tools use the flat Responses format,
and JSON object or JSON Schema output is sent through `text.format`. The
Responses API does not accept stop sequences, multiple candidates, presence or
frequency penalties, a random seed, or legacy `function_call` behavior; the
client rejects those options before sending a request.

Reasoning round-trips through the Responses API. A returned reasoning item
becomes a `schema.ThinkingPart` whose text is the summary and whose signature
is the reasoning item id; encrypted reasoning content becomes a
`schema.RedactedThinkingPart`. Passing the assistant message back on a later
turn re-emits the reasoning item with its id, summary, and encrypted content so
the model keeps its prior reasoning context. Reasoning token usage and the
response id are reported in `llms.Choice.generation_info`.

OpenAI-specific options go in `CallOptions.provider_options` and are
validated before any request: `user` (string up to 256 bytes),
`parallel_tool_calls` and `logprobs` (booleans), `service_tier` (`auto`,
`default`, `flex`, or `priority`), and `top_logprobs` (integer 0 to 20).
Unknown keys and wrongly typed values are rejected instead of dropped.
Logprob values are requested but not parsed into choices.
