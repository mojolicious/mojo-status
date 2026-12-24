use Mojo::Base -strict;

BEGIN { $ENV{MOJO_REACTOR} = 'Mojo::Reactor::Poll' }

use Test::More;
use Config;

plan skip_all => 'Real fork is required!' if $Config{d_pseudofork};

use Mojo::File qw(tempdir);
use Mojo::IOLoop::Server;
use Mojo::UserAgent;
use Mojo::Util  qw(steady_time);
use Time::HiRes qw(usleep);

# Prefork server with 3 workers
my $dir    = tempdir;
my $lib    = Mojo::File->new('lib')->to_abs;
my $script = $dir->child('app.pl')->spew(<<'EOS');
use Mojolicious::Lite;
use Mojo::Server::Prefork;
app->log->level('fatal');
plugin 'Status';
get '/pid' => sub { shift->render(text => $$) };
get '/block' => sub { sleep 6; shift->render(text => $$) };
my ($port, $pid_file) = @ARGV;
Mojo::Server::Prefork->new(
  app                => app,
  heartbeat_interval => 0.5,
  listen             => ["http://127.0.0.1:$port"],
  pid_file           => $pid_file,
  silent             => 1,
  workers            => 3
)->run;
EOS
my $port    = Mojo::IOLoop::Server->generate_port;
my $manager = open my $server, '-|', $^X, "-I$lib", "$script", $port, $dir->child('prefork.pid')
  or die "Can't start server: $!";

END {
  if ($manager) { local $?; kill 'KILL', $manager }
}

# New connection for every request
sub fetch {
  my $path = shift;
  my $ua   = Mojo::UserAgent->new(max_connections => 0, request_timeout => 3);
  return $ua->get("http://127.0.0.1:$port$path")->res;
}

# Wait for a condition, and return the data
sub status_until {
  my $cb  = shift;
  my $end = steady_time + 15;
  my $data;
  while (steady_time < $end) {
    $data = eval { fetch('/mojo-status.json')->json };
    return $data if $data && $cb->($data);
    usleep 100000;
  }
  return $data;
}

sub ready {
  grep { $_->{rss} > 0 } values %{shift->{workers}};
}

subtest 'All workers' => sub {
  my $data = status_until(sub { ready(shift) == 3 });
  is ready($data),       3, 'three workers';
  is $data->{processed}, 0, 'no requests';
  ok !$data->{workers}{$manager}, 'manager is not a worker';
};

subtest 'Requests are counted no matter which worker is asked' => sub {
  my %pids;
  $pids{fetch('/pid')->text}++ for 1 .. 60;
  my $data = status_until(sub { shift->{processed} == 60 });
  is $data->{processed},              60,        'sixty requests';
  is $data->{workers}{$_}{processed}, $pids{$_}, 'right number of requests' for keys %pids;
};

subtest 'Killed worker' => sub {
  my $pid = fetch('/pid')->text;
  status_until(sub { shift->{processed} == 61 });
  kill 'KILL', $pid;
  my $data = status_until(sub { !$_[0]{workers}{$pid} && ready($_[0]) == 3 });
  ok !$data->{workers}{$pid}, 'worker is gone';
  is ready($data),       3,  'worker has been replaced';
  is $data->{processed}, 61, 'no requests are missing';
  ok $data->{slowest}[0], 'slowest requests have been kept';
};

subtest 'Blocked worker' => sub {
  my $ua = Mojo::UserAgent->new;
  $ua->get("http://127.0.0.1:$port/block" => sub { });
  Mojo::IOLoop->timer(0.5 => sub { Mojo::IOLoop->stop });
  Mojo::IOLoop->start;

  my $blocked = sub {
    grep { $_->{seen} > 2 } values %{shift->{workers}};
  };
  my $data = status_until(sub { $blocked->(shift) });
  my ($worker) = $blocked->($data);
  ok $worker, 'one worker is blocked';
  is $worker->{last}{request}, 'GET /block', 'right request';
  cmp_ok $worker->{last}{time}, '>', 1, 'right time';
};

subtest 'Graceful stop with a server status ui that is still open' => sub {
  my $ua = Mojo::UserAgent->new;
  is $ua->get("http://127.0.0.1:$port/mojo-status.json")->res->code, 200, 'right status';
  my $start = steady_time;
  kill 'QUIT', $manager;
  waitpid $manager, 0;
  undef $manager;
  cmp_ok steady_time - $start, '<', 20, 'stopped';
};

done_testing;
