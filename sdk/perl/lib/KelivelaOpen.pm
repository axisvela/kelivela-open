package KelivelaOpen;

use strict;
use warnings;
use JSON::PP ();
use MIME::Base64 qw(encode_base64 decode_base64);
use HTTP::Tiny;

our $PROTOCOL_VERSION = '0.1.0';

sub new {
    my ($class, $base_url, $token, $transport) = @_;
    die 'baseUrl and token are required'
        unless defined $base_url && length $base_url && defined $token && length $token;
    $base_url =~ s{/+$}{};
    my $self = bless {
        base => "$base_url/sandbox/v1",
        token => $token,
        transport => $transport || sub { _http_transport(@_) },
    }, $class;
    return $self;
}

sub request {
    my ($self, $method, $path, $body, $key) = @_;
    my @headers = ('Authorization' => 'Bearer ' . $self->{token});
    push @headers, 'Idempotency-Key' => $key if defined $key && length $key;
    my $payload;
    if (defined $body) {
        push @headers, 'Content-Type' => 'application/json';
        $payload = JSON::PP->new->canonical->allow_nonref->encode($body);
    }
    my ($status, $text) = $self->{transport}->($method, $self->{base} . $path, \@headers, $payload);
    if ($status < 200 || $status >= 300) {
        my $detail = eval { JSON::PP->new->decode($text) } || {};
        my $error = ref($detail) eq 'HASH' ? ($detail->{error} || {}) : {};
        die "kelivela: " . ($error->{code} || 'UNAVAILABLE') . ": " .
            ($error->{message} || "unexpected status $status");
    }
    return {} unless defined $text && $text =~ /\S/;
    return JSON::PP->new->decode($text);
}

sub info { $_[0]->request('GET', '/info') }

sub create_sandbox {
    my ($self, $key, $body) = @_;
    die 'idempotencyKey is required' unless defined $key && length $key;
    return $self->request('POST', '/sandboxes', $body, $key);
}

sub get_sandbox { $_[0]->request('GET', '/sandboxes/' . quote($_[1])) }
sub attach_sandbox { $_[0]->request('POST', '/sandboxes/' . quote($_[1]) . '/attach') }

sub close_sandbox {
    my ($self, $id, $key) = @_;
    die 'idempotencyKey is required' unless defined $key && length $key;
    return $self->request('POST', '/sandboxes/' . quote($id) . '/close', undef, $key);
}

sub wait_sandbox {
    my ($self, $id, $timeout, $closed) = @_;
    my $deadline = time + $timeout;
    while (1) {
        my $value = $self->get_sandbox($id);
        my @states = $closed ? qw(closed failed cleanup_unknown)
                             : qw(ready closed failed cleanup_unknown);
        return $value if grep { $_ eq $value->{state} } @states;
        die "kelivela: DEADLINE_EXCEEDED: sandbox $id remained $value->{state}"
            if time >= $deadline;
        select(undef, undef, undef, 0.05);
    }
}

sub wait_sandbox_closed { $_[0]->wait_sandbox($_[1], $_[2], 1) }

sub write_file {
    my ($self, $id, $path, $data) = @_;
    return $self->request('PUT', '/sandboxes/' . quote($id) . '/files?path=' . quote($path),
        { contentBase64 => encode_base64($data, '') });
}

sub read_file {
    my ($self, $id, $path) = @_;
    my $value = $self->request('GET', '/sandboxes/' . quote($id) . '/files?path=' . quote($path));
    return (decode_base64($value->{contentBase64} // ''), $value);
}

sub list_entries {
    my ($self, $id, $path) = @_;
    my $value = $self->request('GET', '/sandboxes/' . quote($id) . '/entries?path=' . quote($path // ''));
    return $value->{entries} // [];
}

sub delete_file {
    my ($self, $id, $path, $recursive) = @_;
    my $suffix = $recursive ? '&recursive=true' : '';
    $self->request('DELETE', '/sandboxes/' . quote($id) . '/files?path=' . quote($path) . $suffix);
    return;
}

sub submit_operation {
    my ($self, $id, $key, $body) = @_;
    die 'idempotencyKey is required' unless defined $key && length $key;
    return $self->request('POST', '/sandboxes/' . quote($id) . '/operations', $body, $key);
}

sub wait_operation {
    my ($self, $id, $timeout) = @_;
    my $deadline = time + $timeout;
    while (1) {
        my $value = $self->request('GET', '/operations/' . quote($id));
        return $value if grep { $_ eq $value->{state} }
            qw(succeeded failed canceled outcome_unknown);
        die "kelivela: DEADLINE_EXCEEDED: operation $id remained $value->{state}"
            if time >= $deadline;
        select(undef, undef, undef, 0.05);
    }
}

sub quote {
    my ($value) = @_;
    $value = '' unless defined $value;
    $value =~ s/([^A-Za-z0-9_.~-])/sprintf('%%%02X', ord($1))/ge;
    return $value;
}

sub _http_transport {
    my ($method, $url, $headers, $body) = @_;
    my %headers = @$headers;
    my $response = HTTP::Tiny->new(timeout => 30, max_redirect => 0)->request($method, $url, {
        headers => \%headers,
        content => $body,
    });
    return ($response->{status}, $response->{content});
}

1;
