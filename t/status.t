use Mojo::Base -strict;

BEGIN { $ENV{MOJO_REACTOR} = 'Mojo::Reactor::Poll' }

use Test::More;
use Config;
use Mojolicious::Lite;
use Mojo::IOLoop;
use Mojo::Promise;
use Test::Mojo;

my $route = any '/status';

plugin Status => {return_to => '/does_not_exist', route => $route, slowest => 5};

get '/' => {text => 'Hello Mojo!'};

get '/slow' => sub {
  my $c = shift;
  $c->render_later;
  Mojo::IOLoop->timer(0.25 => sub { $c->render(text => 'Slow!') });
};

get '/code/:code' => sub {
  my $c = shift;
  $c->render(text => 'Code', status => $c->param('code'));
};

get '/block' => sub {
  my $c = shift;
  select undef, undef, undef, 1.6;
  $c->render(text => 'Blocked!');
};

get '/hang' => sub { shift->render_later };

websocket '/echo' => sub {
  my $c = shift;
  $c->on(message => sub { shift->send(shift) });
};

get '/subprocess' => sub {
  my $c = shift;
  $c->render_later;
  Mojo::IOLoop->subprocess(
    sub {
      return $$;
    },
    sub {
      my ($subprocess, $err, $pid) = @_;
      $c->render(text => $pid);
    }
  );
};

my $t = Test::Mojo->new;

sub wait_for {
  Mojo::Promise->timer(shift)->wait;
}

subtest 'Basics' => sub {
  $t->get_ok('/status.json')
    ->status_is(200)
    ->content_type_is('application/json;charset=UTF-8')
    ->header_is('Cache-Control' => 'no-store')
    ->json_is('/processed' => 0)
    ->json_is('/slowest'   => []);
  $t->get_ok('/')->status_is(200)->content_is('Hello Mojo!');
  $t->get_ok('/status.json')
    ->status_is(200)
    ->json_is('/processed'              => 1)
    ->json_is('/stats/success'          => 1)
    ->json_is('/slowest/0/method'       => 'GET')
    ->json_is('/slowest/0/path'         => '/')
    ->json_is('/slowest/0/worker'       => $$)
    ->json_is("/workers/$$/processed"   => 1)
    ->json_is("/workers/$$/active"      => 0)
    ->json_is("/workers/$$/requests"    => [])
    ->json_is("/workers/$$/connections" => 1)
    ->json_is("/workers/$$/last"        => undef);
  $t->json_has("/$_")            for qw(started now stats/started slowest/0/request_id slowest/0/client slowest/0/time);
  $t->json_has("/workers/$$/$_") for qw(cpu rss lag seen started);
};

subtest 'Responses' => sub {
  $t->get_ok("/code/$_")->status_is($_) for 204, 302, 404, 500, 503;
  $t->get_ok('/status.json')
    ->status_is(200)
    ->json_is('/processed'          => 6)
    ->json_is('/stats/info'         => 0)
    ->json_is('/stats/success'      => 2)
    ->json_is('/stats/redirect'     => 1)
    ->json_is('/stats/client_error' => 1)
    ->json_is('/stats/server_error' => 2);
};

subtest 'Unusual requests' => sub {
  my @warnings;
  local $SIG{__WARN__} = sub { push @warnings, shift };
  my $method = 'X' x 1000;
  $t->ua->start($t->ua->build_tx($method => '/'));
  $t->get_ok('/status.json')->json_is('/processed' => 7);
  my ($entry) = grep { $_->{method} =~ /^X/ } @{$t->tx->res->json('/slowest')};
  is $entry->{path}, '', 'no path' if $entry;
  is_deeply \@warnings, [], 'no warnings';
};

subtest 'Slowest and latency' => sub {
  $t->get_ok('/slow?foo=bar')->status_is(200);
  $t->get_ok('/slow?foo=baz')->status_is(200);
  $t->get_ok('/status.json')->status_is(200)->json_has('/slowest/4')->json_hasnt('/slowest/5');
  my $slowest = $t->tx->res->json('/slowest');
  is $slowest->[0]{path}, '/slow', 'right path';
  like $slowest->[0]{query}, qr/^foo=ba[rz]$/, 'right query';
  cmp_ok $slowest->[0]{time}, '>=', 0.2, 'right time';
  is_deeply [grep { $_->{path} eq '/slow' } @$slowest], [$slowest->[0]], 'only one entry per path';

  # 0.1 milliseconds times the square root of 2 for every bucket
  my $latency = $t->tx->res->json('/latency');
  my $total   = 0;
  $total += $_ for @$latency;
  is $total, 9, 'all requests';
  my $slow = 0;
  $slow += $latency->[$_] for grep { 0.0001 * 2**(($_ + 1) / 2) > 0.24 } 0 .. $#$latency;
  is $slow, 2, 'two slow requests';
};

subtest 'Active request' => sub {
  my $tx = $t->ua->build_tx(GET => '/hang?a=b');
  $t->ua->inactivity_timeout(0);
  $t->ua->start($tx => sub { });
  wait_for(0.25);
  $t->get_ok('/status.json')
    ->status_is(200)
    ->json_is("/workers/$$/active"              => 1)
    ->json_is("/workers/$$/requests/0/path"     => '/hang')
    ->json_is("/workers/$$/requests/0/query"    => 'a=b')
    ->json_is("/workers/$$/requests/0/protocol" => 'http')
    ->json_is("/workers/$$/requests/0/client"   => '127.0.0.1')
    ->json_hasnt("/workers/$$/requests/1");
  cmp_ok $t->tx->res->json("/workers/$$/requests/0/read"), '>', 0, 'bytes read';
  my $processed = $t->tx->res->json('/processed');

  # Client is gone before there was a response
  Mojo::IOLoop->remove($tx->connection);
  wait_for(0.25);
  $t->get_ok('/status.json')
    ->status_is(200)
    ->json_is('/processed'           => $processed + 1)
    ->json_is("/workers/$$/active"   => 0)
    ->json_is("/workers/$$/requests" => []);
};

subtest 'WebSocket' => sub {
  $t->get_ok('/status.json');
  my $before = $t->tx->res->json;
  my $ws     = Test::Mojo->new(app);
  $ws->ua->ioloop(Mojo::IOLoop->singleton);
  $ws->websocket_ok('/echo')->send_ok('hi')->message_ok->message_is('hi');
  $t->get_ok('/status.json')
    ->json_is("/workers/$$/requests/0/path"     => '/echo')
    ->json_is("/workers/$$/requests/0/protocol" => 'ws');
  $ws->finish_ok;
  wait_for(0.25);
  $t->get_ok('/status.json')
    ->json_is("/workers/$$/requests" => [])
    ->json_is('/processed'           => $before->{processed} + 1)
    ->json_is('/stats/info'          => 1)
    ->json_is('/latency'             => $before->{latency});
};

subtest 'Event loop lag' => sub {
  wait_for(1.1);
  $t->get_ok('/block')->status_is(200);
  wait_for(0.05);
  $t->get_ok('/status.json');
  cmp_ok $t->tx->res->json("/workers/$$/lag"), '>', 0.4, 'worker has been blocked';
};

subtest 'App and static files' => sub {
  $t->get_ok('/status')->status_is(200)->content_type_like(qr/html/)->element_exists('#status[data-config]');
  my $config = Mojo::JSON::from_json($t->tx->res->dom->at('#status')->{'data-config'});
  is $config->{returnTo}, '/does_not_exist', 'right path';
  is $config->{data},     '/status.json',    'right path';
  is $config->{reset},    '/status/reset',   'right path';
  is $config->{slowest},  5,                 'right number';
  $t->get_ok('/mojo-status/app/status.js')->status_is(200)->content_type_like(qr/javascript/);
  $t->get_ok('/mojo-status/app/status.css')->status_is(200)->content_type_like(qr/css/);
  $t->get_ok("/mojo-status/app/assets/fa-$_-400.woff2")->status_is(200) for qw(brands regular);
};

subtest 'Server status ui is not part of its own statistics' => sub {
  $t->get_ok('/status.json');
  my $processed = $t->tx->res->json('/processed');
  $t->get_ok('/status')->status_is(200);
  $t->get_ok('/mojo-status/app/status.css')->status_is(200);
  $t->get_ok('/status.json')->json_is('/processed' => $processed);
};

subtest 'Theme' => sub {
  $t->get_ok('/status')->element_exists('html[data-bs-theme=light]');
  $t->get_ok('/status' => {Cookie => 'mojo_status_theme=dark'})->element_exists('html[data-bs-theme=dark]');
};

subtest 'Reset' => sub {
  $t->post_ok('/status/reset')->status_is(403)->json_is('/error' => 'Bad CSRF token');
  $t->get_ok('/status.json')->json_has('/slowest/2');
  my $started = $t->tx->res->json('/stats/started');
  $t->get_ok('/status');
  my $token = Mojo::JSON::from_json($t->tx->res->dom->at('#status')->{'data-config'})->{csrfToken};
  $t->post_ok('/status/reset' => form => {csrf_token => $token})->status_is(200);
  $t->get_ok('/status.json')->json_is('/processed' => 0)->json_is('/slowest' => [])->json_is('/stats/success' => 0);
  cmp_ok $t->tx->res->json('/stats/started'), '>', $started, 'new time';
  $t->get_ok('/')->status_is(200);
  $t->get_ok('/status.json')->json_is('/processed' => 1)->json_is('/slowest/0/path' => '/');
};

SKIP: {
  skip 'Subprocess does not work with fork emulation', 1 if $Config{d_pseudofork};

  subtest 'Subprocess' => sub {
    $t->get_ok('/subprocess')->status_is(200);
    my $pid = $t->tx->res->text;
    $t->get_ok('/status.json')->json_has("/workers/$$")->json_hasnt("/workers/$pid")->json_is('/processed' => 2);
  };
}

subtest 'Not enough memory' => sub {
  my $app = Mojolicious->new;
  ok !eval { $app->plugin(Status => {size => 1234}); 1 }, 'size is too small';
};

done_testing;
