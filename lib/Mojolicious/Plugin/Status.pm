package Mojolicious::Plugin::Status;
use Mojo::Base 'Mojolicious::Plugin';

use BSD::Resource qw(getrusage);
use List::Util    qw(max);
use Mojo::File    qw(path);
use Mojo::IOLoop;
use Mojo::JSON                              qw(decode_json encode_json);
use Mojo::Util                              qw(steady_time);
use Mojolicious::Plugin::Status::Scoreboard qw(ACTIVE BUCKETS CONNECTIONS CPU LAG LATENCY PROCESSED REQUESTS RSS);
use Scalar::Util                            qw(weaken);
use Time::HiRes                             qw(time);

use constant MACOS => $^O eq 'darwin';

# Seconds between updates, and for how long to publish activity after the server status ui has asked for it
use constant {INTERVAL => 1, WATCH => 10};

# Most active requests to publish per worker, and characters of values from the client to keep
use constant {MAX_ACTIVITY => 200, MAX_CLIENT => 64, MAX_TARGET => 512};

# Files of the server status ui should not show up in its own statistics
use constant ASSETS => 'GET /mojo-status/app/';

# Latency buckets grow by the square root of 2, starting with 0.1 milliseconds
use constant BUCKET_FACTOR => 2 / log 2;

our $VERSION = '2.0';

sub register {
  my ($self, $app, $config) = @_;

  # Config
  my $prefix = $config->{route} // $app->routes->any('/mojo-status');
  $prefix->to(return_to => $config->{return_to} // '/');
  $self->{limit} = $config->{slowest} // 10;

  # Has to be shared by all workers, and therefore needs to exist before they get started
  $self->{board} = Mojolicious::Plugin::Status::Scoreboard->new($config->{size});
  @$self{qw(active connections slowest)} = ({}, {}, {});

  # One callback for all requests
  weaken(my $weak = $self);
  $self->{finish} = sub { $weak->_finish(shift) };

  # Only the two built-in servers are supported for now
  $app->hook(before_server_start => sub { $self->_start(@_) });

  # Static files
  my $resources = path(__FILE__)->sibling('resources');
  push @{$app->static->paths}, $resources->child('public')->to_string;

  # Templates
  push @{$app->renderer->paths}, $resources->child('templates')->to_string;

  # Routes
  $prefix->get('/' => [format => ['json']] => {format => undef, mojo_status => $self} => \&_dashboard)
    ->name('mojo_status');
  $prefix->post('/reset' => {mojo_status => $self} => \&_reset)->name('mojo_status_reset');
}

sub _activity {
  my $self = shift;

  # Nobody should see old activity
  my $board = $self->{board};
  unless ($board->watched) {
    $board->store('activity') if delete $self->{published};
    return;
  }

  my $now    = steady_time;
  my @active = sort { $a->[1] <=> $b->[1] } values %{$self->{active}};
  splice @active, MAX_ACTIVITY if @active > MAX_ACTIVITY;
  $board->store(activity => map { encode_json(_entry($_, $now - $_->[1])) } @active);
  $self->{published} = 1;
}

sub _connection {
  my ($self, $id) = @_;

  # Internal servers can use other event loops
  my $connections = $self->{connections};
  return delete $connections->{$id} unless my $stream = Mojo::IOLoop->stream($id);
  $stream->on(close => sub { delete $connections->{$id} });
}

sub _dashboard {
  my $c = shift;
  _ignore($c);
  $c->respond_to(html => {template => 'mojo-status/app'}, json => \&_data);
}

sub _data {
  my $c = shift;

  # This worker does not have to wait for its next update
  my $self  = $c->stash('mojo_status');
  my $board = $self->{board};
  $board->watch(WATCH);
  $self->_publish;

  # Workers have already encoded most of the data
  my $all     = $board->snapshot;
  my @workers = map {
    my $activity = delete $_->{activity};
    my $worker   = encode_json $_;
    chop $worker;
    qq{"$_->{pid}":$worker,"requests":[$activity]\}};
  } @{$all->{workers}};
  my %stats;
  @stats{qw(info success redirect client_error server_error)} = @{$all->{responses}};
  my $json = encode_json {
    latency   => $all->{latency},
    now       => time,
    processed => $all->{processed},
    started   => $all->{started},
    stats     => {started => $all->{reset}, %stats}
  };
  chop $json;
  $json .= ',"slowest":[' . join(',', @{$all->{slowest}}) . '],"workers":{' . join(',', @workers) . '}}';

  $c->res->headers->cache_control('no-store');
  $c->render(data => $json, format => 'json');
}

sub _entry {
  my ($active, $time) = @_;

  my ($tx, undef, $request) = @$active;
  my ($method, $path) = split / /, $request, 2;
  my $req   = $tx->req;
  my $proto = $tx->is_websocket ? 'ws' : 'http';
  $proto .= 's' if $req->is_secure;
  my $stream = Mojo::IOLoop->stream($tx->connection);

  return {
    client     => substr($tx->remote_address // '', 0, MAX_CLIENT),
    method     => $method,
    path       => $path // '',
    protocol   => $proto,
    query      => substr($req->url->query->to_string, 0, MAX_TARGET),
    read       => $stream ? $stream->bytes_read : 0,
    request_id => $req->request_id,
    started    => time - $time,
    status     => $tx->res->code,
    time       => $time,
    worker     => $$,
    written    => $stream ? $stream->bytes_written : 0
  };
}

sub _finish {
  my ($self, $tx) = @_;

  return unless my $active = delete $self->{active}{$tx->connection};

  my $board   = $self->{board};
  my $numbers = $board->numbers;
  $numbers->[REQUESTS]++;
  $numbers->[PROCESSED]++;
  my $class = int(($tx->res->code // 0) / 100);
  $numbers->[PROCESSED + $class]++ if $class >= 1 && $class <= 5;

  # WebSockets are supposed to be open for a long time
  unless ($tx->is_websocket) {
    my $time   = steady_time - $active->[1];
    my $bucket = $time > 0.0001 ? int(log($time * 10000) * BUCKET_FACTOR) : 0;
    $numbers->[LATENCY + ($bucket < BUCKETS ? $bucket : BUCKETS - 1)]++;
    $self->_slowest($active, $time);
  }

  $board->save;
}

# The server status ui should not show up in its own statistics, or get blamed for blocking a worker
sub _ignore {
  my $c    = shift;
  my $self = $c->stash('mojo_status');
  delete $self->{active}{$c->tx->connection // ''};
  $self->{board}->breadcrumb(0, '');
  return $self;
}

sub _publish {
  my $self = shift;

  # The manager might not have assigned a slot yet
  my $board = $self->{board};
  unless ($board->owned) {
    return unless $board->claim;
    $self->_rank(@{decode_json('[' . $board->load('slowest') . ']')});
  }

  $self->{slowest} = {} if $board->touch;
  my $numbers = $board->numbers;
  my ($utime, $stime, $maxrss) = getrusage;
  $numbers->[CPU] = $utime + $stime;

  # macOS actually returns bytes instead of kilobytes
  $numbers->[RSS]         = MACOS ? $maxrss : $maxrss * 1024;
  $numbers->[CONNECTIONS] = keys %{$self->{connections}};
  $numbers->[ACTIVE]      = keys %{$self->{active}};
  $self->_activity;
  $board->save;
}

sub _rank {
  my ($self, @entries) = @_;

  # Only the slowest request for every method and path
  my $slowest = $self->{slowest};
  for my $entry (@entries) {
    my $request = "$entry->{method} $entry->{path}";
    $slowest->{$request} = $entry if !$slowest->{$request} || $slowest->{$request}{time} < $entry->{time};
  }

  my @requests = sort { $slowest->{$b}{time} <=> $slowest->{$a}{time} } keys %$slowest;
  delete @$slowest{splice @requests, $self->{limit}} if @requests > $self->{limit};
  $self->{threshold} = @requests ? $slowest->{$requests[-1]}{time} : 0;
  $self->{board}->store(slowest => map { encode_json($slowest->{$_}) } @requests);
}

sub _request {
  my ($self, $c) = @_;

  my $tx = $c->tx;
  return unless defined(my $id = $tx->connection);

  # Everything else is only looked up if it is actually needed
  my $req     = $tx->req;
  my $request = substr $req->method . ' ' . $req->url->path->to_abs_string, 0, MAX_TARGET;
  return if index($request, ASSETS) == 0;
  my $now = steady_time;
  $self->{active}{$id} = [$tx, $now, $request];
  $self->{board}->breadcrumb($now, $request);
  $self->{connections}{$id}++ or $self->_connection($id);
  $tx->on(finish => $self->{finish});
}

sub _reset {
  my $c = shift;

  my $v = $c->validation;
  return $c->render(json => {error => 'Bad CSRF token'}, status => 403) if $v->csrf_protect->has_error('csrf_token');

  my $self = _ignore($c);
  $self->{board}->reset;
  $self->_publish;
  $c->render(json => {});
}

sub _slowest {
  my ($self, $active, $time) = @_;

  my $slowest = $self->{slowest};
  if    (my $entry = $slowest->{$active->[2]}) { return if $entry->{time} >= $time }
  elsif (keys %$slowest >= $self->{limit})     { return if !$self->{limit} || $self->{threshold} >= $time }

  $self->_rank(_entry($active, $time));
}

sub _start {
  my ($self, $server, $app) = @_;

  return $app->log->warn('Server not supported by Mojolicious::Plugin::Status')
    unless $server->isa('Mojo::Server::Daemon');

  # User agents can start more servers later on
  return if $self->{started}++;

  # The manager is the only process allowed to assign slots
  my $board = $self->{board};
  if ($server->isa('Mojo::Server::Prefork')) {
    $server->on(
      spawn => sub {
        my ($server, $pid) = @_;
        $app->log->warn("Worker $pid has no server status, size of Mojolicious::Plugin::Status is too small")
          unless $board->assign($pid);
      }
    );
    $server->on(reap => sub { $board->release(pop) });
  }
  else {
    Mojo::IOLoop->next_tick(sub { $board->assign($$) });
  }

  $app->hook(before_dispatch => sub { $self->_request(@_) });
  Mojo::IOLoop->next_tick(sub { $self->_tick });
  Mojo::IOLoop->recurring(INTERVAL, sub { $self->_tick });
}

sub _tick {
  my $self = shift;

  # Late updates mean that something else has been blocking the event loop
  my $now  = steady_time;
  my $last = $self->{last};
  $self->{board}->numbers->[LAG] = $last ? max(0, $now - $last - INTERVAL) : 0;
  $self->{last} = $now;
  $self->_publish;
}

1;

=encoding utf8

=head1 NAME

Mojolicious::Plugin::Status - Mojolicious server status

=head1 SYNOPSIS

  # Mojolicious
  $self->plugin('Status');

  # Mojolicious::Lite
  plugin 'Status';

  # Secure access to the server status ui with Basic authentication
  my $under = $self->routes->under('/status' => sub ($c) {
    return 1 if $c->req->url->to_abs->userinfo eq 'Bender:rocks';
    $c->res->headers->www_authenticate('Basic');
    $c->render(text => 'Authentication required!', status => 401);
    return undef;
  });
  $self->plugin('Status' => {route => $under});

=head1 DESCRIPTION

=begin html

<p>
  <img alt="Screenshot" src="https://raw.github.com/mojolicious/mojo-status/main/examples/status.png?raw=true"
    width="600px">
</p>

=end html

L<Mojolicious::Plugin::Status> is a L<Mojolicious> plugin providing a live server status ui for L<Mojo::Server::Daemon>
and L<Mojo::Server::Prefork> (including L<Mojo::Server::Hypnotoad>). Note that this module is B<EXPERIMENTAL> and should
therefore only be used for debugging purposes.

Every worker process keeps its own statistics in a separate part of an anonymous mapped memory segment, so there are no
locks, and the overhead does not depend on the number of connections. Details about active requests are only collected
while somebody is looking at the server status ui. See L<Mojolicious::Plugin::Status::Scoreboard> for more.

=head1 STATES

Workers in the server status ui can be in one of three states.

=head2 idle

There are no active requests.

=head2 active

There is at least one active request, that includes WebSocket connections.

=head2 blocked

The event loop has not been running for more than 3 seconds, so the worker is not able to do anything else. The request
shown is the last one that was started, which is usually the one to blame.

=head1 JSON

All data is also available as JSON, just append C<.json> to the path of the server status ui.

  $ curl http://127.0.0.1:3000/mojo-status.json

There is one list of slowest requests per worker, they are neither sorted nor merged. C<latency> contains the number of
requests for 40 buckets, starting with 0.1 milliseconds, and growing by the square root of 2.

=head1 OPTIONS

L<Mojolicious::Plugin::Status> supports the following options.

=head2 return_to

  # Mojolicious::Lite
  plugin Status => {return_to => 'some_route'};

Name of route or path to return to when leaving the server status ui, defaults to C</>.

=head2 route

  # Mojolicious::Lite
  plugin Status => {route => app->routes->any('/status')};

L<Mojolicious::Routes::Route> object to attach the server status ui to, defaults to generating a new one with the
prefix C</mojo-status>.

=head2 size

  # Mojolicious::Lite
  plugin Status => {size => 1048576};

Size of anonymous mapped memory to use for storing statistics, defaults to C<52428800> (50 MiB). Every worker needs 64
KiB, and so does the directory, so the default is enough for 799 workers. Only memory that is actually used by workers
counts towards the memory usage of the server.

=head2 slowest

  # Mojolicious::Lite
  plugin Status => {slowest => 5}; 

Number of slowest requests to track, defaults to C<10>.

=head1 METHODS

L<Mojolicious::Plugin::Status> inherits all methods from L<Mojolicious::Plugin> and implements the following new ones.

=head2 register

  my $route = $plugin->register(Mojolicious->new);

Register renderer and helper in L<Mojolicious> application.

=head1 BUNDLED FILES

The L<Mojolicious::Plugin::Status> distribution includes a few files with different licenses that have been bundled for
internal use.

=head2 Artwork

  Copyright (C) 2018, Sebastian Riedel.

Licensed under the CC-SA License, Version 4.0 L<http://creativecommons.org/licenses/by-sa/4.0>.

=head2 Bootstrap

  Copyright (C) 2011-2026 The Bootstrap Authors.

Licensed under the MIT License, L<http://creativecommons.org/licenses/MIT>.

=head2 Font Awesome

  Copyright (C) Fonticons, Inc.

Licensed under the CC BY 4.0 License, L<https://creativecommons.org/licenses/by/4.0/>, the SIL OFL 1.1,
L<http://scripts.sil.org/OFL>, and the MIT License, L<http://creativecommons.org/licenses/MIT>.

=head2 Vue.js

  Copyright (C) 2018-present, Yuxi (Evan) You.

Licensed under the MIT License, L<http://creativecommons.org/licenses/MIT>.

=head1 AUTHOR

Sebastian Riedel, C<sri@cpan.org>.

=head1 COPYRIGHT AND LICENSE

Copyright (C) 2018-2026, Sebastian Riedel and others.

This program is free software, you can redistribute it and/or modify it under the terms of the Artistic License version
2.0.

=head1 SEE ALSO

L<Mojolicious>, L<Mojolicious::Guides>, L<https://mojolicious.org>.

=cut
