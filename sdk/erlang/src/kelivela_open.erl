-module(kelivela_open).
-export([new/2, new/3, request/5, info/1, create_sandbox/3, get_sandbox/2,
         attach_sandbox/2, close_sandbox/3, wait_sandbox/4, wait_sandbox_closed/3,
         write_file/4, read_file/3, list_entries/3, delete_file/4,
         submit_operation/4, wait_operation/3]).

new(BaseUrl, Token) -> new(BaseUrl, Token, fun http_transport/4).

new(BaseUrl, Token, Transport) when is_binary(BaseUrl), is_binary(Token) ->
    #{base => unicode:characters_to_binary(string:trim(BaseUrl, trailing, "/")) ,
      token => Token, transport => Transport}.

request(Client, Method, Path, Body, Key) ->
    Headers0 = [{"authorization", "Bearer " ++ binary_to_list(maps:get(token, Client))}],
    Headers = case Key of
        undefined -> Headers0;
        "" -> Headers0;
        _ -> [{"idempotency-key", binary_to_list(Key)} | Headers0]
    end,
    {Payload, Headers1} = case Body of
        undefined -> {undefined, Headers};
        _ -> {iolist_to_binary(json:encode(Body)), [{"content-type", "application/json"} | Headers]}
    end,
    Url = binary_to_list(maps:get(base, Client) ++ Path),
    {Status, Text} = (maps:get(transport, Client))(list_to_atom(string:lowercase(Method)), Url, Headers1, Payload),
    if Status >= 200, Status < 300 ->
           case string:trim(Text) of
               "" -> #{};
               _ -> json:decode(Text)
           end;
       true ->
           Detail = try json:decode(Text) catch _:_ -> #{} end,
           Error = maps:get(<<"error">>, Detail, #{}),
           Code = maps:get(<<"code">>, Error, <<"UNAVAILABLE">>),
           Message = maps:get(<<"message">>, Error, <<"unexpected status">>),
           erlang:error({kelivela, Status, Code, Message})
    end.

info(Client) -> request(Client, "GET", <<"/info">>, undefined, undefined).

create_sandbox(Client, Key, Body) ->
    true = byte_size(Key) > 0,
    request(Client, "POST", <<"/sandboxes">>, Body, Key).

get_sandbox(Client, Id) -> request(Client, "GET", <<"/sandboxes/", Id/binary>>, undefined, undefined).

attach_sandbox(Client, Id) -> request(Client, "POST", <<"/sandboxes/", Id/binary, "/attach">>, undefined, undefined).

close_sandbox(Client, Id, Key) ->
    true = byte_size(Key) > 0,
    request(Client, "POST", <<"/sandboxes/", Id/binary, "/close">>, undefined, Key).

wait_sandbox(Client, Id, TimeoutMs, Closed) ->
    Deadline = erlang:monotonic_time(millisecond) + TimeoutMs,
    wait_sandbox_loop(Client, Id, Deadline, Closed).

wait_sandbox_loop(Client, Id, Deadline, Closed) ->
    Value = get_sandbox(Client, Id),
    State = maps:get(<<"state">>, Value),
    States = case Closed of true -> [<<"closed">>, <<"failed">>, <<"cleanup_unknown">>];
                              false -> [<<"ready">>, <<"closed">>, <<"failed">>, <<"cleanup_unknown">>] end,
    case lists:member(State, States) of
        true -> Value;
        false ->
            case erlang:monotonic_time(millisecond) >= Deadline of
                true -> erlang:error({kelivela, 504, <<"DEADLINE_EXCEEDED">>, State});
                false -> timer:sleep(50), wait_sandbox_loop(Client, Id, Deadline, Closed)
            end
    end.

wait_sandbox_closed(Client, Id, TimeoutMs) -> wait_sandbox(Client, Id, TimeoutMs, true).

write_file(Client, Id, Path, Data) ->
    Body = #{<<"contentBase64">> => base64:encode(Data)},
    request(Client, "PUT", <<"/sandboxes/", Id/binary, "/files?path=", (quote(Path))/binary>>, Body, undefined).

read_file(Client, Id, Path) ->
    Value = request(Client, "GET", <<"/sandboxes/", Id/binary, "/files?path=", (quote(Path))/binary>>, undefined, undefined),
    {base64:decode(maps:get(<<"contentBase64">>, Value, <<>>)), Value}.

list_entries(Client, Id, Path) ->
    Value = request(Client, "GET", <<"/sandboxes/", Id/binary, "/entries?path=", (quote(Path))/binary>>, undefined, undefined),
    maps:get(<<"entries">>, Value, []).

delete_file(Client, Id, Path, Recursive) ->
    Suffix = case Recursive of true -> <<"&recursive=true">>; false -> <<>> end,
    request(Client, "DELETE", <<"/sandboxes/", Id/binary, "/files?path=", (quote(Path))/binary, Suffix/binary>>, undefined, undefined),
    ok.

submit_operation(Client, Id, Key, Body) ->
    true = byte_size(Key) > 0,
    request(Client, "POST", <<"/sandboxes/", Id/binary, "/operations">>, Body, Key).

wait_operation(Client, Id, TimeoutMs) ->
    Deadline = erlang:monotonic_time(millisecond) + TimeoutMs,
    wait_operation_loop(Client, Id, Deadline).

wait_operation_loop(Client, Id, Deadline) ->
    Value = request(Client, "GET", <<"/operations/", Id/binary>>, undefined, undefined),
    State = maps:get(<<"state">>, Value),
    case lists:member(State, [<<"succeeded">>, <<"failed">>, <<"canceled">>, <<"outcome_unknown">>]) of
        true -> Value;
        false ->
            case erlang:monotonic_time(millisecond) >= Deadline of
                true -> erlang:error({kelivela, 504, <<"DEADLINE_EXCEEDED">>, State});
                false -> timer:sleep(50), wait_operation_loop(Client, Id, Deadline)
            end
    end.

http_transport(Method, Url, Headers, Body) ->
    inets:start(), ssl:start(),
    Request = {Url, Headers, "application/json", Body},
    {ok, {{_, Status, _}, _, Response}} = httpc:request(Method, Request, [], [{body_format, binary}]),
    {Status, Response}.

quote(Value) -> uri_string:quote(Value).
