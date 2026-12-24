use Mojo::Base -strict;

use Test::More;
use Config;
use Mojo::JSON                              qw(decode_json);
use Mojo::Util                              qw(steady_time);
use Time::HiRes                             qw(usleep);
use Mojolicious::Plugin::Status::Scoreboard qw(LATENCY PROCESSED REQUESTS);

# Process that has inherited the scoreboard
sub in_child {
  my $cb = shift;
  die "Can't fork: $!" unless defined(my $pid = fork);
  return $pid if $pid;
  POSIX::_exit(eval { $cb->(); 1 } ? 0 : 1);
}

subtest 'Size' => sub {
  my $board = Mojolicious::Plugin::Status::Scoreboard->new;
  is $board->size,  52428800, 'right default size';
  is $board->slots, 799,      'right number of slots';
  is(Mojolicious::Plugin::Status::Scoreboard->new(65536 * 3)->slots, 2, 'right number of slots');
  ok !eval { Mojolicious::Plugin::Status::Scoreboard->new(65536); 1 }, 'too small';
  like $@, qr/Size needs to be at least 131072 bytes/, 'right error';
};

subtest 'Assign, claim and release' => sub {
  my $board = Mojolicious::Plugin::Status::Scoreboard->new(65536 * 3);
  ok !$board->claim, 'no slot yet';
  ok !$board->owned, 'not owned';
  is_deeply $board->snapshot->{workers}, [], 'no workers';

  ok $board->assign($$),  'assigned';
  ok $board->claim,       'claimed';
  ok $board->owned,       'owned';
  ok $board->assign(23),  'assigned';
  ok !$board->assign(24), 'no slots left';
  is_deeply [map { $_->{pid} } @{$board->snapshot->{workers}}], [$$, 23], 'right workers';

  $board->release(24);
  is @{$board->snapshot->{workers}}, 2, 'still two workers';
  $board->release(23);
  is @{$board->snapshot->{workers}}, 1, 'one worker';
  ok $board->assign(24), 'slot is available again';
  is_deeply [map { $_->{pid} } @{$board->snapshot->{workers}}], [$$, 24], 'right workers';
};

subtest 'Numbers, regions and breadcrumb' => sub {
  my $board = Mojolicious::Plugin::Status::Scoreboard->new(65536 * 3);
  $board->assign($$);
  $board->claim;
  $board->touch;
  $board->numbers->[$_]++ for REQUESTS, PROCESSED, PROCESSED + 2, LATENCY + 39;
  $board->save;
  $board->breadcrumb(steady_time - 5, 'GET /foo');
  $board->store(activity => '{"a":1}', '{"a":2}');
  $board->store(slowest  => '{"b":1}');

  my $snapshot = $board->snapshot;
  is $snapshot->{processed}, 1, 'one request';
  is_deeply $snapshot->{responses}, [0, 1, 0, 0, 0], 'right responses';
  is @{$snapshot->{latency}},  40, 'right number of buckets';
  is $snapshot->{latency}[39], 1,  'last bucket';
  is_deeply $snapshot->{slowest}, ['{"b":1}'], 'right entries';
  my $worker = $snapshot->{workers}[0];
  is $worker->{processed},     1,                 'one request';
  is $worker->{activity},      '{"a":1},{"a":2}', 'right entries';
  is $worker->{last}{request}, 'GET /foo',        'right request';
  ok $worker->{last}{time} >= 5 && $worker->{last}{time} < 60, 'right time';
  ok $worker->{seen} >= 0       && $worker->{seen} < 60,       'right heartbeat';

  $board->breadcrumb(steady_time, 'GET /' . 'x' x 1000);
  is length($board->snapshot->{workers}[0]{last}{request}), 256, 'truncated';
};

subtest 'Characters' => sub {
  my $board = Mojolicious::Plugin::Status::Scoreboard->new(65536 * 2);
  $board->assign($$);
  $board->claim;
  $board->numbers->[PROCESSED] = 5;
  $board->save;
  my $request = "GET /\x{2665}";
  utf8::upgrade(my $flagged = 'GET /foo');
  $board->breadcrumb(steady_time, $request);
  is $board->snapshot->{workers}[0]{last}{request}, "GET /\xe2\x99\xa5", 'encoded';
  $board->breadcrumb(steady_time, $flagged);
  is $board->snapshot->{workers}[0]{last}{request}, 'GET /foo', 'right request';
  ok !utf8::is_utf8(${$board->{map}}), 'still bytes';
  is $board->snapshot->{processed}, 5, 'other data not affected';
  $board->breadcrumb(0, '');
  is $board->snapshot->{workers}[0]{last}, undef, 'no request';
};

subtest 'Watch' => sub {
  my $board = Mojolicious::Plugin::Status::Scoreboard->new(65536 * 2);
  ok !$board->watched, 'not watched';
  $board->watch(10);
  ok $board->watched, 'watched';
  $board->watch(-1);
  ok !$board->watched, 'not watched';
};

subtest 'Too much data' => sub {
  my $board = Mojolicious::Plugin::Status::Scoreboard->new(65536 * 3);
  $board->assign($$);
  $board->assign(23);
  $board->claim;
  $board->store(activity => map {qq{{"n":$_}}} 1 .. 100000);
  my $entries = decode_json '[' . $board->load('activity') . ']';
  ok @$entries > 1000 && @$entries < 100000, 'some entries are missing';
  is $entries->[-1]{n}, scalar @$entries, 'only from the end';
  is_deeply [map { $_->{pid} } @{$board->snapshot->{workers}}], [$$, 23], 'other data not affected';
  $board->store(slowest => 'x' x 100000);
  is $board->load('slowest'), '', 'entry too big';
  $board->store(slowest => 'x' x 100000, '{"n":1}');
  is $board->load('slowest'), '{"n":1}', 'other entries are not affected';
};

subtest 'Corrupted data' => sub {
  my $board = Mojolicious::Plugin::Status::Scoreboard->new(65536 * 2);
  $board->assign($$);
  $board->claim;
  $board->store(slowest => '{"b":1}');
  substr ${$board->{map}}, 65536 + 2048 + 8, 1, 'x';
  is $board->load('slowest'), '', 'ignored';
  substr ${$board->{map}}, 65536 + 2048, 4, pack('N', 4294967295);
  is $board->load('slowest'), '', 'ignored';
};

SKIP: {
  skip 'Real fork is required!', 1 if $Config{d_pseudofork};
  require POSIX;

  subtest 'Next worker continues with counters' => sub {
    my $board = Mojolicious::Plugin::Status::Scoreboard->new(65536 * 2);
    for my $processed (1 .. 3) {
      my $pid = in_child(sub {
        until ($board->claim) { usleep 1000 }
        $board->numbers->[$_]++ for REQUESTS, PROCESSED;
        $board->save;
        $board->store(slowest => $board->load('slowest') . $processed);
      });
      ok $board->assign($pid), 'assigned';
      waitpid $pid, 0;
      is $?, 0, 'no problems';
      my $snapshot = $board->snapshot;
      is $snapshot->{workers}[0]{processed}, 1,                         'one request by this worker';
      is $snapshot->{processed},             $processed,                'right total';
      is $snapshot->{slowest}[0],            join('', 1 .. $processed), 'right entries';
      $board->release($pid);
      is $board->snapshot->{processed}, $processed, 'total has not changed';
    }

    # Reset without any workers
    $board->reset;
    my $snapshot = $board->snapshot;
    is $snapshot->{processed}, 0, 'no requests';
    is_deeply $snapshot->{slowest}, [], 'no entries';
    ok $board->assign($$), 'assigned';
    ok $board->claim,      'claimed';
    $snapshot = $board->snapshot;
    is $snapshot->{processed},  0,  'no requests';
    is $board->load('slowest'), '', 'no entries';
  };

  subtest 'Reset by another process' => sub {
    my $board = Mojolicious::Plugin::Status::Scoreboard->new(65536 * 2);
    $board->assign($$);
    $board->claim;
    ok !$board->touch, 'no reset';
    $board->numbers->[PROCESSED] = 5;
    $board->save;
    waitpid in_child(sub { $board->reset }), 0;
    is $board->snapshot->{processed}, 0, 'old numbers are ignored';
    ok $board->touch, 'reset';
    $board->numbers->[PROCESSED]++;
    $board->save;
    is $board->snapshot->{processed}, 1, 'one request';
    ok !$board->touch, 'no reset';
  };

  subtest 'Forked process does not write' => sub {
    my $board = Mojolicious::Plugin::Status::Scoreboard->new(65536 * 2);
    $board->assign($$);
    $board->claim;
    $board->store(activity => 1);
    waitpid in_child(sub {
      $board->numbers->[PROCESSED] = 23;
      $board->save;
      $board->store(activity => 2);
      $board->breadcrumb(1, 'GET /');
      }),
      0;
    is $?, 0, 'no problems';
    my $snapshot = $board->snapshot;
    is $snapshot->{processed},            0,     'no requests';
    is $snapshot->{workers}[0]{activity}, 1,     'right entries';
    is $snapshot->{workers}[0]{last},     undef, 'no request';
  };

  subtest 'Concurrent writers and reader' => sub {
    my $board = Mojolicious::Plugin::Status::Scoreboard->new(65536 * 5);
    my @pids  = map {
      in_child(sub {
        until ($board->claim) { usleep 1000 }
        my $numbers = $board->numbers;
        for my $i (1 .. 20000) {
          $numbers->[PROCESSED]++;
          $board->save;
          $board->store(activity => ($i) x ($i % 500)) if $i % 10 == 0;
        }
      })
    } 1 .. 4;
    $board->assign($_) for @pids;

    my ($invalid, $backwards, $last) = (0, 0, 0);
    for (1 .. 2000) {
      my $snapshot = $board->snapshot;
      $backwards++ if $snapshot->{processed} < $last;
      $last = $snapshot->{processed};
      for my $worker (@{$snapshot->{workers}}) {
        my ($first, @rest) = split /,/, $worker->{activity};
        $invalid++ if grep { $_ ne $first } @rest;
      }
    }
    waitpid $_, 0 for @pids;
    is $invalid,                      0,     'no torn reads';
    is $backwards,                    0,     'counters never go backwards';
    is $board->snapshot->{processed}, 80000, 'no lost updates';
  };
}

done_testing;
