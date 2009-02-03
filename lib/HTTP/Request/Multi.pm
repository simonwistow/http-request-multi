package HTTP::Request::Multi;

use strict;
use MIME::Entity;
use MIME::Parser;
use HTTP::Request;
use HTTP::Response;
use constant ID_FIELD => 'Multipart-RequestID';

=head1 NAME

HTTP::Request::Multi - send multiple HTTP requests in parallel

=head1 SYNOPIS

    my %requests = (
        1 => HTTP::Request->new(GET  => "http://example.com"),
        2 => HTTP::Request->new(POST => "http://example.com/upload.cgi, "Testing"),
    );
    # NOTE: what method is worked out automatically
    my $req = HTTP::Request::Multi->create_request("http://example.com/multi", \%requests);
    my $res = $ua->request($req);

    # parse the response 
    if ($res->is_success) {
        my %map =  HTTP::Request::Multi->parse_response($res);
        # 1 will be a response to the GET, 2 will be the response to the POST
    }

=head1 METHODS

=cut

=head2 create_request <url> [requests]

=head2 create_request <url> [header] [requests]

Create a new multi requests object.

=cut
sub create_request {
    my $class = shift;
    my $url   = shift || die "You must pass in a uri";
    my ($headers, $requests) = @_;

    if (!defined $requests) {
        $requests = $headers;
        $headers  = undef;
    }

    # If all requests are gets then this is a GET
    # otherwise make it a POST by default
    # TODO: allow force override of this
    my $meth = (scalar(grep { 'GET' ne $_->method } values %$requests))? "POST" : "GET";
    my $msg  = $class->_create_msg(%$requests);

    # Create the request
    return HTTP::Request->new($meth => $url, $headers, $msg->as_string);
}

sub _create_msg {
    my $class = shift;
    my %parts = @_;
    my $msg  = MIME::Entity->build( Type => 'multipart/parallel', 'X-Mailer' => undef );
    foreach my $key (keys %parts) {
        my $part = $parts{$key};
        # Add the key as a header and then create a new part for the message
        $part->header( ID_FIELD() => $key );
        $msg->attach( Type       => 'TEXT', Data => $part->as_string );
    }
    return $msg;

}

=head create_response [header] [responses]

Create a new multi-part HTTP::Response object.

=cut
sub create_response {
    my $class     = shift;
    my ($headers, $responses) = @_;
    if (!defined $responses) {
        $responses = $headers;
        $headers   = undef;
    }
    my $msg  = $class->_create_msg(%$responses);
    # Create the response
    # TODO allow passing in of code and message
    my $code = 207;
    my $res  = HTTP::Response->new($code => "OK", $headers, $msg->as_string);
    $res->protocol('HTTP/1.0');
    unless (defined $res->content_length) {
        use bytes;
        $res->content_length(length $res->content);
    }
    return $res;
    
}

=head2 parse_request <HTTP::Request>

Returns a hash of Request-IDs to HTTP::Requests.

=cut 
sub parse_request {
    my $class   = shift;
    my $request = shift;
    return $class->_parse_message($request, 'HTTP::Request');
}

=head2 parse_response <HTTP::Response>

Returns a hash of Request-IDs to HTTP::Responses

Assumes that the response was a success.

=cut
sub parse_response {
    my $class    = shift;
    my $response = shift;
    return $class->_parse_message($response, 'HTTP::Response');
}

sub _parse_message {
    my $class     = shift;
    my $message   = shift;
    my $ret_class = shift; 

    # Create a new MIME parser with the content of the response
    # TODO some sort of verification?
    my $mime      = $class->_parser->parse_data($message->content);


    # Now extract the response from each part 
    # and map it to the Request-ID
    my %map;
    foreach my $part ($mime->parts) {
        my $res = $ret_class->parse($part->body_as_string);
        my $id  = $res->header(ID_FIELD());
        $map{$id} = $res;
    }
    return %map;
}

our $parser;
sub _parser {
    unless ($parser) {
        $parser = MIME::Parser->new;
        $parser->output_to_core(1);
    }
    return $parser;
}

1;
