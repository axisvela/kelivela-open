function test_client()
  addpath(fileparts(mfilename('fullpath')));
  global kelivela_files;
  kelivela_files = struct();
  transport = @fake_transport;
  client = kelivela_client('http://127.0.0.1:18080', 'token', transport);
  assert(strcmp(kelivela_info(client).protocolVersion, '0.1.0'));
  sandbox = kelivela_create_sandbox(client, 'create', struct( ...
    'templateId', 'reference', 'templateVersion', '1', 'ttlSeconds', 60, ...
    'capabilities', {{'files.read', 'files.write', 'commands.execute'}}, ...
    'requirements', struct('network', 'deny', 'isolation', 'none')));
  sandbox = kelivela_wait_sandbox(client, sandbox.id, 2, false);
  kelivela_write_file(client, sandbox.id, 'note.txt', 'hello');
  [data, ~] = kelivela_read_file(client, sandbox.id, 'note.txt');
  assert(strcmp(char(data(:)'), 'hello'));
  operation = kelivela_wait_operation(client, ...
    kelivela_submit_operation(client, sandbox.id, 'echo', ...
      struct('kind', 'command', 'argv', {{'echo', 'ok'}})).id, 2);
  assert(operation.exitCode == 0);
  kelivela_delete_file(client, sandbox.id, 'note.txt', false);
  kelivela_close_sandbox(client, sandbox.id, 'close');
  assert(strcmp(kelivela_wait_sandbox(client, sandbox.id, 2, true).state, 'closed'));
  disp('Octave SDK self-test passed');
end

function [text, status] = fake_transport(method, url, headers, body)
  global kelivela_files;
  parsed = regexp(url, '^[^/]+//[^/]+(/[^?]*)(\?.*)?$', 'tokens', 'once');
  path = parsed{1};
  query = ''; if numel(parsed) > 1, query = parsed{2}; end
  target = regexprep(query, '^\?path=([^&]*).*$', '$1');
  send = @(s, p) deal(jsonencode(p), s);
  if strcmp(path, '/sandbox/v1/info')
    [text, status] = send(200, struct('protocolVersion', '0.1.0'));
  elseif strcmp(path, '/sandbox/v1/sandboxes')
    [text, status] = send(202, struct('id', 'sbx-1', 'state', 'ready'));
  elseif strcmp(path, '/sandbox/v1/sandboxes/sbx-1')
    state = 'ready';
    if isfield(kelivela_files, 'closed'), state = 'closed'; end
    [text, status] = send(200, struct('id', 'sbx-1', 'state', state));
  elseif !isempty(strfind(path, '/close'))
    kelivela_files.closed = true;
    [text, status] = send(202, struct('id', 'sbx-1', 'state', 'closed'));
  elseif !isempty(strfind(path, '/files'))
    key = strrep(target, '.', '_');
    if strcmp(method, 'PUT')
      payload = jsondecode(body);
      kelivela_files.(key) = payload.contentBase64;
      [text, status] = send(200, struct('path', target, 'name', target, 'size', 5));
    elseif strcmp(method, 'DELETE')
      kelivela_files = rmfield(kelivela_files, key);
      [text, status] = send(204, struct());
    else
      [text, status] = send(200, struct('path', target, 'name', target, ...
        'contentBase64', kelivela_files.(key)));
    end
  elseif !isempty(strfind(path, '/entries'))
    [text, status] = send(200, struct('entries', {{}}));
  elseif !isempty(strfind(path, '/operations/'))
    [text, status] = send(200, struct('id', 'op-1', 'sandboxId', 'sbx-1', ...
      'kind', 'command', 'state', 'succeeded', 'exitCode', 0));
  elseif !isempty(strfind(path, '/operations'))
    [text, status] = send(202, struct('id', 'op-1', 'sandboxId', 'sbx-1', ...
      'kind', 'command', 'state', 'queued'));
  else
    [text, status] = send(404, struct('error', struct('code', 'NOT_FOUND')));
  end
end
