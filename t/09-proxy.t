#!perl
# Runs examples/proxy.psgi against a small web server on 127.0.0.1.
# Skipped unless the modules the example and this test need are installed.
use strict;
use warnings;
use Test::More;
use File::Spec;
use HTTP::Request;
use HTTP::Request::Multi;

BEGIN {
    for my $module (qw(Plack::Test Plack::Util HTTP::Server::PSGI Test::TCP LWP::Parallel::UserAgent)) {
        eval "require $module; 1" or plan skip_all => "examples/proxy.psgi tests need $module";
    }
}

my $proxy_file = File::Spec->catfile('examples', 'proxy.psgi');

# The server the proxy fetches from
my $backend_app = sub {
    my $env = shift;
    my $path = $env->{PATH_INFO};
    if ($path eq '/hello') {
        return [200, ['Content-Type' => 'text/plain'], ["Hello\n"]];
    }
    if ($path eq '/echo') {
        my $body = '';
        while ($env->{'psgi.input'}->read(my $chunk, 8192)) { $body .= $chunk }
        return [200, ['Content-Type' => 'application/octet-stream', 'X-Method' => $env->{REQUEST_METHOD}], [$body]];
    }
    return [404, ['Content-Type' => 'text/plain'], ["Not found\n"]];
};

my $backend = Test::TCP->new(
    host => '127.0.0.1',
    code => sub {
        my $port = shift;
        HTTP::Server::PSGI->new(host => '127.0.0.1', port => $port)->run($backend_app);
    },
);
my $base = 'http://127.0.0.1:' . $backend->port;

# Loads the proxy with MULTI_PROXY_HOSTS set to $hosts (undef for unset),
# and returns the app and any warnings from loading it.
sub load_proxy {
    my ($hosts) = @_;
    my @warnings;
    # Loading the file again redefines its subroutines: not what this is about
    local $SIG{__WARN__} = sub { push @warnings, @_ unless $_[0] =~ /^Subroutine \w+ redefined/ };
    local $ENV{MULTI_PROXY_HOSTS} = $hosts;
    delete local $ENV{MULTI_PROXY_HOSTS} unless defined $hosts;
    my $app = Plack::Util::load_psgi($proxy_file);
    return ($app, @warnings);
}

# Sends %requests through the proxy app as one multipart/parallel request
# and returns its HTTP::Response
sub multi_request {
    my ($app, %requests) = @_;
    my $test = Plack::Test->create($app);
    return $test->request(HTTP::Request::Multi->create_request('http://localhost/', \%requests));
}

my $binary = join '', map { chr } 0 .. 255;
$binary .= "\r";    # ends in a carriage return, which is sent base64 encoded

subtest 'Fetches allowed hosts and refuses the rest' => sub {
    my ($app, @warnings) = load_proxy('127.0.0.1');
    is_deeply(\@warnings, [], 'No warning when MULTI_PROXY_HOSTS is set');

    my $response = multi_request($app,
        hello     => HTTP::Request->new(GET  => "$base/hello"),
        echo      => HTTP::Request->new(POST => "$base/echo", ['Content-Type' => 'application/octet-stream'], $binary),
        missing   => HTTP::Request->new(GET  => "$base/missing"),
        elsewhere => HTTP::Request->new(GET  => 'http://example.com/'),
        ftp       => HTTP::Request->new(GET  => 'ftp://127.0.0.1/file'),
    );
    is($response->code, 207, q{The proxy answers 207 Multi-Status});
    like($response->content_type, qr{^multipart/parallel}, 'with a multipart/parallel response');

    my %parts = eval { HTTP::Request::Multi->parse_response($response) };
    is($@, q{}, q{The response parses}) or return;
    is_deeply([sort keys %parts], [qw(echo elsewhere ftp hello missing)], 'One response for each request, by ID');

    is($parts{hello}->code, 200, 'hello: 200');
    is($parts{hello}->content, "Hello\n", 'hello: the backend\'s body');

    is($parts{echo}->code, 200, 'echo: 200');
    is($parts{echo}->header('X-Method'), 'POST', 'echo: sent as a POST');
    is($parts{echo}->content, $binary, 'echo: a binary body comes back unchanged');

    is($parts{missing}->code, 404, 'missing: the backend\'s 404 is passed on');

    is($parts{elsewhere}->code, 403, 'elsewhere: a host not in MULTI_PROXY_HOSTS is refused');
    like($parts{elsewhere}->content, qr/Not allowed to fetch from example\.com/, 'elsewhere: and says why');

    is($parts{ftp}->code, 400, 'ftp: a URL that isn\'t http or https is refused');
};

subtest 'An unreachable server gives an error response for that request only' => sub {
    my ($app) = load_proxy('127.0.0.1');
    my $closed = Test::TCP::empty_port();
    my $response = multi_request($app,
        hello => HTTP::Request->new(GET => "$base/hello"),
        down  => HTTP::Request->new(GET => "http://127.0.0.1:$closed/"),
    );
    is($response->code, 207, q{The proxy answers 207 Multi-Status});
    my %parts = eval { HTTP::Request::Multi->parse_response($response) };
    is($@, q{}, q{The response parses}) or return;
    is($parts{hello}->code, 200, 'hello still works');
    cmp_ok($parts{down}->code, '>=', 500, 'down: a 5xx error');
};

subtest 'Two requests for the same URL both get answers' => sub {
    my ($app) = load_proxy('127.0.0.1');
    my $response = multi_request($app,
        first  => HTTP::Request->new(GET => "$base/hello"),
        second => HTTP::Request->new(GET => "$base/hello"),
    );
    my %parts = eval { HTTP::Request::Multi->parse_response($response) };
    is($@, q{}, q{The response parses}) or return;
    is($parts{first}->code,  200, 'first: 200');
    is($parts{second}->code, 200, 'second: 200');
    is($parts{second}->content, "Hello\n", 'second: the backend\'s body');
};

subtest 'Without MULTI_PROXY_HOSTS it warns and fetches anything' => sub {
    my ($app, @warnings) = load_proxy(undef);
    is(scalar @warnings, 1, 'One warning');
    like($warnings[0], qr/MULTI_PROXY_HOSTS isn't set/, 'about MULTI_PROXY_HOSTS');

    my $response = multi_request($app, hello => HTTP::Request->new(GET => "$base/hello"));
    my %parts = eval { HTTP::Request::Multi->parse_response($response) };
    is($@, q{}, q{The response parses}) or return;
    is($parts{hello}->code, 200, 'Fetches from a host nobody listed');
};

subtest 'Bad requests to the proxy' => sub {
    my ($app) = load_proxy('127.0.0.1');
    my $test = Plack::Test->create($app);

    my $get = $test->request(HTTP::Request->new(GET => 'http://localhost/'));
    is($get->code, 405, 'A GET gets 405');

    my $junk = $test->request(HTTP::Request->new(POST => 'http://localhost/', ['Content-Type' => 'text/plain'], "Hello\n"));
    is($junk->code, 400, 'A POST that isn\'t multipart/parallel gets 400');
    like($junk->content, qr/multipart\/parallel/, 'with the reason');
    unlike($junk->content, qr/ line \d+/, 'and no file and line number');
};

done_testing;
