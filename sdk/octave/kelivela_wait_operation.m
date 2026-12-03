function value = kelivela_wait_operation(client, id, timeout)
  deadline = tic;
  while true
    value = kelivela_request(client, 'GET', ['/operations/' kelivela_quote(id)]);
    if any(strcmp(value.state, {'succeeded', 'failed', 'canceled', 'outcome_unknown'}))
      return;
    end
    if toc(deadline) >= timeout
      error('kelivela:timeout', 'kelivela: DEADLINE_EXCEEDED: operation %s remained %s', ...
            id, value.state);
    end
    pause(0.05);
  end
end
