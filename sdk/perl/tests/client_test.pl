use strict;
use warnings;
use lib 'lib';
use KelivelaOpen;
use JSON::PP ();
use MIME::Base64 qw(encode_base64 decode_base64);

my %files;
my ($ready, $closed) = (0, 0);
my $transport = sub {
    my ($method, $url, $headers, $body) = @_;
    my ($path, $query) = $url =~ m{/sandbox/v1([^?]*)(?:\?(.*))?$};
    my %query = map { split /=/, $_, 2 } split /&/, ($query // '');
    my $target = $query{path} // '';
    my $send = sub {
        my ($status, $payload) = @_;
        return ($status, defined $payload ? JSON::PP->new->canonical->encode($payload) : '');
    };
    return $send->(200, { protocolVersion => '0.1.0' }) if $path eq '/info';
    if ($path eq '/sandboxes') {
        $ready = 0;
        return $send->(202, { id => 'sbx-1', state => 'creating' });
    }
    if ($path eq '/sandboxes/sbx-1') {
        if (!$ready) { $ready = 1; return $send->(200, { id => 'sbx-1', state => 'ready' }); }
        return $send->(200, { id => 'sbx-1', state => $closed ? 'closed' : 'ready' });
    }
    if ($path =~ m{/close$}) {
        $closed = 1;
        return $send->(202, { id => 'sbx-1', state => 'closed' });
    }
    if ($path =~ m{/files$}) {
        if ($method eq 'PUT') {
            my $payload = JSON::PP->new->decode($body);
            $files{$target} = decode_base64($payload->{contentBase64});
            return $send->(200, { path => $target, name => $target, size => length($files{$target}) });
        }
        if ($method eq 'DELETE') {
            delete $files{$target};
            return $send->(204, undef);
        }
        return $send->(200, { path => $target, name => $target,
            contentBase64 => encode_base64($files{$target}, '') });
    }
    if ($path =~ m{/entries$}) {
        my @entries = map { { path => $_, name => $_ } } keys %files;
        return $send->(200, { entries => \@entries });
    }
    if ($path =~ m{/operations/}) {
        return $send->(200, { id => 'op-1', sandboxId => 'sbx-1', kind => 'command',
            state => 'succeeded', exitCode => 0, stdout => 'ok' });
    }
    if ($path =~ m{/operations$}) {
        return $send->(202, { id => 'op-1', sandboxId => 'sbx-1', kind => 'command', state => 'queued' });
    }
    return $send->(404, { error => { code => 'NOT_FOUND' } });
};

my $client = KelivelaOpen->new('http://127.0.0.1:18080', 'token', $transport);
die 'info' unless $client->info->{protocolVersion} eq '0.1.0';
my $sandbox = $client->create_sandbox('create', {
    templateId => 'reference', templateVersion => '1', ttlSeconds => 60,
    capabilities => ['files.read', 'files.write', 'commands.execute'],
    requirements => { network => 'deny', isolation => 'none' },
});
$sandbox = $client->wait_sandbox($sandbox->{id}, 2, 0);
$client->write_file($sandbox->{id}, 'note.txt', 'hello');
my ($data) = $client->read_file($sandbox->{id}, 'note.txt');
die 'read' unless $data eq 'hello';
my $operation = $client->wait_operation(
    $client->submit_operation($sandbox->{id}, 'echo',
        { kind => 'command', argv => ['echo', 'ok'] })->{id}, 2);
die 'operation' unless $operation->{exitCode} == 0;
$client->delete_file($sandbox->{id}, 'note.txt', 0);
$client->close_sandbox($sandbox->{id}, 'close');
die 'closed' unless $client->wait_sandbox_closed($sandbox->{id}, 2)->{state} eq 'closed';
print "Perl SDK self-test passed\n";
