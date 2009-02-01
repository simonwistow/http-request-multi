package HTTP::Request::Multi;

use strict;
use base qw(HTTP::Request);
use MIME::Entity;
use MIME::Parser;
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
    my $req = HTTP::Request::Multi->new("http://example.com/multi", \%requests);
    my $res = $ua->request($req);

    # parse the response 
    if ($res->is_success) {
        my %map =  HTTP::Request::Multi->parse_response($res);
        # 1 will be a response to the GET, 2 will be the response to the POST
    }

=head1 METHODS

=cut

=head2 new <url> [requests]

=head2 new <url> [header] [requests]

Create a new multi requests object.

=cut
sub new {
    my $class = shift;
    my $url   = shift || die "You must pass in a uri";
    my ($headers, $requests) = @_;

    # If all requests are gets then this is a GET
    # otherwise make it a POST by default
    # TODO: allow force override of this
    my $meth = 'GET';
    my $msg  = MIME::Entity->build( Type => 'multipart/parallel', 'X-Mailer' => undef );
    foreach my $key (keys %$requests) {
        my $req = $requests->{$key};
        $meth = 'POST' unless 'GET' eq $req->method;
        # Add the key as a header and then create a new part for the message
        $req->header( ID_FIELD() => $key );
        $msg->attach( Type       => 'TEXT', Data => $req->as_string );
    }
    # Create the request
    return $class->SUPER::new($meth => $url, $headers, $msg->as_string);
}

=head2 parse_response <HTTP::Response>

Returns a hash of Request-IDs to HTTP::Responses

Assumes that the response was a success.

=cut
sub parse_response {
    my $class = shift;
    my $res   = shift;

    # Create a new MIME parser with the content of the response
    # TODO some sort of verification?
    my $msg   = MIME::Parser->parse_data($res->content);

    # Now extract the response from each part 
    # and map it to the Request-ID
    my %map;
    foreach my $part ($msg->parts) {
        my $res = HTTP::Response->parse($part->as_string);
        my $id  = $res->header(ID_FIELD());
        $map{$id} = $res;
    }
    return %map;

}

1;
