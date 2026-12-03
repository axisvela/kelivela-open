function [value, status] = kelivela_request(client, method, path, query, body, key)
  if nargin < 4, query = struct(); end
  if nargin < 5, body = []; end
  if nargin < 6, key = ''; end
  url = [client.base_url '/sandbox/v1' path];
  names = fieldnames(query);
  if !isempty(names)
    parts = cell(1, numel(names));
    for i = 1:numel(names)
      parts{i} = [names{i} '=' kelivela_quote(query.(names{i}))];
    end
    url = [url '?' strjoin(parts, '&')];
  end
  headers = {'Authorization', ['Bearer ' client.token]};
  if !isempty(key)
    headers = [headers, {'Idempotency-Key', key}];
  end
  payload = '';
  if !isempty(body)
    headers = [headers, {'Content-Type', 'application/json'}];
    payload = jsonencode(body);
  end
  [text, status] = client.transport(method, url, headers, payload);
  if status < 200 || status >= 300
    try
      detail = jsondecode(text);
      code = detail.error.code;
      message = detail.error.message;
      request_id = '';
      operation_id = '';
      if isfield(detail.error, 'requestId'), request_id = detail.error.requestId; end
      if isfield(detail.error, 'operationId'), operation_id = detail.error.operationId; end
    catch
      code = 'UNAVAILABLE';
      message = sprintf('unexpected status %d', status);
      request_id = '';
      operation_id = '';
    end
    error('kelivela:error', 'kelivela: %s: %s [%d]', code, message, status);
  end
  if isempty(strtrim(text))
    value = struct();
  else
    value = jsondecode(text);
  end
end
