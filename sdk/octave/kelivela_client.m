function client = kelivela_client(base_url, token, transport)
  if nargin < 3
    transport = @kelivela_http_transport;
  end
  if isempty(base_url) || isempty(token)
    error('kelivela:invalid', 'baseUrl and token are required');
  end
  client = struct('base_url', regexprep(base_url, '/+$', ''), ...
                  'token', token, 'transport', transport);
end
