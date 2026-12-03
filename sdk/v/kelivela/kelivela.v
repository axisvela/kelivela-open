module kelivela

import encoding.base64
import net.http
import time
import x.json2

pub const protocol_version = '0.1.0'

pub type Transport = fn (method string, url string, headers map[string]string, body string) !(int, string)

pub struct Client {
pub mut:
	base      string
	token     string
	transport Transport = unsafe { nil }
}

fn default_transport(method string, url string, headers map[string]string, body string) !(int, string) {
	mut request_headers := http.new_header()
	for name, value in headers {
		request_headers.add_custom(name, value)!
	}
	method_value := match method {
		'POST' { http.Method.post }
		'PUT' { http.Method.put }
		'DELETE' { http.Method.delete }
		else { http.Method.get }
	}
	response := http.fetch(
		url: url
		method: method_value
		data: body
		header: request_headers
	)!
	return response.status_code, response.body
}

pub fn new_client(base_url string, token string, transport ?Transport) !Client {
	if base_url == '' || token == '' {
		return error('baseUrl and token are required')
	}
	return Client{
		base: base_url.trim_right('/') + '/sandbox/v1'
		token: token
		transport: transport or { default_transport }
	}
}

pub fn (client Client) request(method string, path string, body ?json2.Any, key string) !json2.Any {
	mut headers := map[string]string{}
	headers['Authorization'] = 'Bearer ' + client.token
	if key != '' {
		headers['Idempotency-Key'] = key
	}
	payload := if value := body { json2.encode[json2.Any](value) } else { '' }
	status, text := client.transport(method, client.base + path, headers, payload)!
	if status < 200 || status >= 300 {
		detail := json2.decode[json2.Any](text) or { json2.Any(map[string]json2.Any{}) }
		obj := detail.as_map()
		err_obj := (obj['error'] or { json2.Any(map[string]json2.Any{}) }).as_map()
		code := (err_obj['code'] or { json2.Any('UNAVAILABLE') }).str()
		message := (err_obj['message'] or { json2.Any('unexpected status ${status}') }).str()
		return error('kelivela: ${code}: ${message}')
	}
	if text.trim_space() == '' {
		return json2.Any(map[string]json2.Any{})
	}
	return json2.decode[json2.Any](text)!
}

pub fn (client Client) info() !json2.Any {
	return client.request('GET', '/info', none, '')
}

pub fn (client Client) create_sandbox(key string, body json2.Any) !json2.Any {
	if key == '' { return error('idempotencyKey is required') }
	return client.request('POST', '/sandboxes', body, key)
}

pub fn (client Client) get_sandbox(id string) !json2.Any {
	return client.request('GET', '/sandboxes/' + id, none, '')
}

pub fn (client Client) attach_sandbox(id string) !json2.Any {
	return client.request('POST', '/sandboxes/' + id + '/attach', none, '')
}

pub fn (client Client) close_sandbox(id string, key string) !json2.Any {
	if key == '' { return error('idempotencyKey is required') }
	return client.request('POST', '/sandboxes/' + id + '/close', none, key)
}

pub fn (client Client) wait_sandbox(id string, timeout_ms i64, closed bool) !json2.Any {
	deadline := time.now().unix_milli() + timeout_ms
	for {
		value := client.get_sandbox(id)!
		obj := value.as_map()
		state := (obj['state'] or { json2.Any('') }).str()
		done := if closed {
			state in ['closed', 'failed', 'cleanup_unknown']
		} else {
			state in ['ready', 'closed', 'failed', 'cleanup_unknown']
		}
		if done { return value }
		if time.now().unix_milli() >= deadline {
			return error('kelivela: DEADLINE_EXCEEDED: sandbox ${id} remained ${state}')
		}
		time.sleep(50 * time.millisecond)
	}
	return error('unreachable')
}

pub fn (client Client) wait_sandbox_closed(id string, timeout_ms i64) !json2.Any {
	return client.wait_sandbox(id, timeout_ms, true)
}

pub fn (client Client) write_file(id string, path string, data []u8) !json2.Any {
	mut body := map[string]json2.Any{}
	body['contentBase64'] = json2.Any(base64.encode(data))
	return client.request('PUT', '/sandboxes/${id}/files?path=${path}', json2.Any(body), '')
}

pub fn (client Client) read_file(id string, path string) !(string, json2.Any) {
	value := client.request('GET', '/sandboxes/${id}/files?path=${path}', none, '')!
	obj := value.as_map()
	encoded := (obj['contentBase64'] or { json2.Any('') }).str()
	return base64.decode_str(encoded), value
}

pub fn (client Client) list_entries(id string, path string) ![]json2.Any {
	value := client.request('GET', '/sandboxes/${id}/entries?path=${path}', none, '')!
	obj := value.as_map()
	return (obj['entries'] or { json2.Any([]json2.Any{}) }).as_array()
}

pub fn (client Client) delete_file(id string, path string, recursive bool) ! {
	suffix := if recursive { '&recursive=true' } else { '' }
	_ := client.request('DELETE', '/sandboxes/${id}/files?path=${path}${suffix}', none, '')!
}

pub fn (client Client) submit_operation(id string, key string, body json2.Any) !json2.Any {
	if key == '' { return error('idempotencyKey is required') }
	return client.request('POST', '/sandboxes/${id}/operations', body, key)
}

pub fn (client Client) wait_operation(id string, timeout_ms i64) !json2.Any {
	deadline := time.now().unix_milli() + timeout_ms
	for {
		value := client.request('GET', '/operations/${id}', none, '')!
		obj := value.as_map()
		state := (obj['state'] or { json2.Any('') }).str()
		if state in ['succeeded', 'failed', 'canceled', 'outcome_unknown'] { return value }
		if time.now().unix_milli() >= deadline {
			return error('kelivela: DEADLINE_EXCEEDED: operation ${id} remained ${state}')
		}
		time.sleep(50 * time.millisecond)
	}
	return error('unreachable')
}
