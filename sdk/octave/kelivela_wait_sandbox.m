function value = kelivela_wait_sandbox(client, id, timeout, closed)
  if nargin < 4, closed = false; end
  deadline = tic;
  while true
    value = kelivela_get_sandbox(client, id);
    if closed
      done = any(strcmp(value.state, {'closed', 'failed', 'cleanup_unknown'}));
    else
      done = any(strcmp(value.state, {'ready', 'closed', 'failed', 'cleanup_unknown'}));
    end
    if done, return; end
    if toc(deadline) >= timeout
      error('kelivela:timeout', 'kelivela: DEADLINE_EXCEEDED: sandbox %s remained %s', ...
            id, value.state);
    end
    pause(0.05);
  end
end
