package Mojolicious::Plugin::Status::Scoreboard;
use Mojo::Base -base;

use Carp                qw(croak);
use Compress::Raw::Zlib ();
use Exporter            qw(import);
use File::Map           qw(map_anonymous);
use Mojo::Util          qw(steady_time);
use Time::HiRes         qw(time);

# Numbers of a worker, everything from PROCESSED on belongs to the slot and is inherited by the next worker
use constant {
  EPOCH       => 0,
  STARTED     => 1,
  SEEN        => 2,
  LAG         => 3,
  CPU         => 4,
  RSS         => 5,
  CONNECTIONS => 6,
  ACTIVE      => 7,
  REQUESTS    => 8,
  PROCESSED   => 9,
  LATENCY     => 15,
  BUCKETS     => 40
};
use constant NUMBERS => LATENCY + BUCKETS;

# The first slot is the header, slots are multiples of all common page sizes, so workers never share a cache line
use constant {SLOT => 65536, WATCHED => 8, RESET => 16, USED => 24, DIRECTORY => 64};
use constant {BREADCRUMB => 1024, BREADCRUMB_SIZE => 256};
use constant REGIONS => {slowest => [2048, 14336], activity => [16384, 49152]};

our @EXPORT_OK = qw(ACTIVE BUCKETS CONNECTIONS CPU LAG LATENCY PROCESSED REQUESTS RSS);

sub assign {
  my ($self, $pid) = @_;

  my @pids = $self->_pids($self->slots);
  my ($i) = grep { !$pids[$_] } 0 .. $#pids;
  return undef unless defined $i;

  # The slot has no other writer until the process id is published
  my $offset = ($i + 1) * SLOT;
  $self->_write($offset + 8 * STARTED,            pack 'd*', time, steady_time, (0) x (PROCESSED - LAG));
  $self->_write($offset + BREADCRUMB,             pack 'd',  0);
  $self->_write($offset + REGIONS->{activity}[0], pack 'NN', 0, 0);
  $self->_write(USED,                             pack 'd',  $i + 1) if $i >= $self->_number(USED);
  $self->_write(DIRECTORY + 4 * $i,               pack 'N',  $pid);

  return 1;
}

sub breadcrumb {
  my ($self, $time, $request) = @_;
  return unless $self->owned;

  # Characters would upgrade the whole memory segment
  utf8::encode $request if utf8::is_utf8 $request;
  substr ${$self->{map}}, $self->{offset} + BREADCRUMB, 8 + BREADCRUMB_SIZE, pack 'da' . BREADCRUMB_SIZE, $time,
    $request;
}

sub claim {
  my $self = shift;

  my @pids = $self->_pids($self->_number(USED));
  my ($i) = grep { $pids[$_] == $$ } 0 .. $#pids;
  return undef unless defined $i;
  @$self{qw(offset pid)} = (($i + 1) * SLOT, $$);

  # Continue with the numbers of the previous worker
  my $numbers = $self->{numbers};
  my @old     = $self->_numbers($self->{offset});
  my $epoch   = $self->_number(RESET);
  if ($old[EPOCH] == $epoch) { $numbers->[$_] += $old[$_] for PROCESSED .. NUMBERS - 1 }
  else                       { $self->store('slowest') }
  @$numbers[EPOCH, STARTED] = ($epoch, $old[STARTED]);

  return 1;
}

sub load {
  my ($self, $name, $offset) = @_;
  $offset //= $self->{offset};

  # Try again if the writer was not done yet
  my ($start, $size) = @{REGIONS->{$name}};
  for (1 .. 3) {
    my ($len, $crc) = unpack 'NN', substr ${$self->{map}}, $offset + $start, 8;
    next if $len > $size - 8;
    my $bytes = substr ${$self->{map}}, $offset + $start + 8, $len;
    return $bytes if Compress::Raw::Zlib::crc32($bytes) == $crc;
  }

  return '';
}

sub new {
  my $self = shift->SUPER::new(size => shift // 52428800);

  # The directory has to fit into the header
  my $slots = int($self->{size} / SLOT) - 1;
  croak 'Size needs to be at least ' . 2 * SLOT . ' bytes' if $slots < 1;
  my $max = (SLOT - DIRECTORY) / 4;
  $self->{slots} = $slots > $max ? $max : $slots;

  map_anonymous my $map, $self->{size}, 'shared';
  @$self{qw(map numbers pid)} = (\$map, [(0) x NUMBERS], 0);
  my $now = time;
  $self->_write(0, pack 'd4', $now, 0, $now, 0);

  return $self;
}

sub numbers { shift->{numbers} }

sub owned { $_[0]{pid} == $$ }

sub release {
  my ($self, $pid) = @_;
  my @pids = $self->_pids($self->_number(USED));
  $pids[$_] == $pid and $self->_write(DIRECTORY + 4 * $_, pack 'N', 0) for 0 .. $#pids;
}

# Has to be different every time, but the system clock can be adjusted
sub reset {
  my $self = shift;
  my ($now, $last) = (time, $self->_number(RESET));
  $self->_write(RESET, pack 'd', $now > $last ? $now : $last + 0.001);
}

sub save {
  my $self = shift;
  return unless $self->owned;
  substr ${$self->{map}}, $self->{offset}, 8 * NUMBERS, pack 'd' . NUMBERS, @{$self->{numbers}};
}

sub size { shift->{size} }

sub slots { shift->{slots} }

sub snapshot {
  my $self = shift;

  my ($started, undef, $epoch, $used) = unpack 'd4', substr ${$self->{map}}, 0, 32;
  my $now    = steady_time;
  my @pids   = $self->_pids($used);
  my @totals = (0) x NUMBERS;
  my (@slowest, @workers);

  for my $i (0 .. $#pids) {
    my $offset  = ($i + 1) * SLOT;
    my @numbers = $self->_numbers($offset);
    if ($numbers[EPOCH] == $epoch) {
      $totals[$_] += $numbers[$_] for PROCESSED .. NUMBERS - 1;
      my $slowest = $self->load(slowest => $offset);
      push @slowest, $slowest if length $slowest;
    }
    next unless $pids[$i];

    my ($time, $request) = unpack 'dZ*', substr ${$self->{map}}, $offset + BREADCRUMB, 8 + BREADCRUMB_SIZE;
    push @workers,
      {
      activity    => $self->load(activity => $offset),
      active      => $numbers[ACTIVE],
      connections => $numbers[CONNECTIONS],
      cpu         => $numbers[CPU],
      lag         => $numbers[LAG],
      last        => $time ? {request => $request, time => $now - $time} : undef,
      pid         => $pids[$i],
      processed   => $numbers[REQUESTS],
      rss         => $numbers[RSS],
      seen        => $now - $numbers[SEEN],
      started     => $numbers[STARTED]
      };
  }

  return {
    latency   => [@totals[LATENCY .. NUMBERS - 1]],
    processed => $totals[PROCESSED],
    reset     => $epoch,
    responses => [@totals[PROCESSED + 1 .. PROCESSED + 5]],
    slowest   => \@slowest,
    started   => $started,
    workers   => \@workers
  };
}

# Only whole entries, ignoring those there is no room for
sub store {
  my ($self, $name, @entries) = @_;
  return unless $self->owned;

  my ($start, $size) = @{REGIONS->{$name}};
  my $bytes = '';
  for my $entry (@entries) {
    next if length($bytes) + length($entry) + 9 > $size;
    $bytes .= length $bytes ? ",$entry" : $entry;
  }
  $self->_write($self->{offset} + $start, pack('NN', length $bytes, Compress::Raw::Zlib::crc32($bytes)) . $bytes);
}

# Returns true if the numbers had to be reset
sub touch {
  my $self = shift;

  my $numbers = $self->{numbers};
  $numbers->[SEEN] = steady_time;
  return undef if (my $epoch = $self->_number(RESET)) == $numbers->[EPOCH];

  $numbers->[EPOCH] = $epoch;
  $numbers->[$_] = 0 for PROCESSED .. NUMBERS - 1;
  $self->store('slowest');

  return 1;
}

sub watch { shift->_write(WATCHED, pack 'd', steady_time + shift) }

sub watched { $_[0]->_number(WATCHED) > steady_time }

sub _number { unpack 'd', substr ${$_[0]{map}}, $_[1], 8 }

sub _numbers { unpack 'd*', substr ${$_[0]{map}}, $_[1], 8 * NUMBERS }

sub _pids { unpack 'N*', substr ${$_[0]{map}}, DIRECTORY, 4 * $_[1] }

sub _write { substr ${$_[0]{map}}, $_[1], length $_[2], $_[2] }

1;

=encoding utf8

=head1 NAME

Mojolicious::Plugin::Status::Scoreboard - Lock-free scoreboard

=head1 SYNOPSIS

  use Mojolicious::Plugin::Status::Scoreboard qw(PROCESSED);

  # Before forking
  my $board = Mojolicious::Plugin::Status::Scoreboard->new;

  # Manager
  $board->assign($pid);
  $board->release($pid);

  # Worker
  $board->claim;
  $board->numbers->[PROCESSED]++;
  $board->save;

  # Any process
  my $snapshot = $board->snapshot;

=head1 DESCRIPTION

L<Mojolicious::Plugin::Status::Scoreboard> uses L<File::Map> to share the statistics of many processes in an anonymous
mapped memory segment. There are no locks, because every part of the memory has only one writer.

The memory is divided into slots with a size of 64 KiB. The first one is the header, with a directory of process ids that
is only written by the process managing the workers. All others belong to one worker each, and contain

=over 2

=item * a block of numbers, every one of them an aligned 8 byte value, so reading them needs no protection

=item * a breadcrumb with the most recently started request, to identify what is blocking a worker

=item * two regions with fragments of JSON, protected by checksums, so readers can tell if a writer was not done yet

=back

Counters are never lost when a worker stops, the next worker to use the slot continues with them. Memory for slots that
have never been used is not touched, and does therefore not count towards the memory usage of the server.

=head1 METHODS

L<Mojolicious::Plugin::Status::Scoreboard> inherits all methods from L<Mojo::Base> and implements the following new ones.

=head2 assign

  my $bool = $board->assign($pid);

Assign a free slot to a worker, returns false if there are none left. May only be called by the manager process.

=head2 breadcrumb

  $board->breadcrumb($steady_time, 'GET /foo');

Leave information about the request that is about to be processed, a time of C<0> removes it again.

=head2 claim

  my $bool = $board->claim;

Take over the slot that has been assigned to this process, returns false if there is none yet.

=head2 load

  my $json = $board->load('slowest');
  my $json = $board->load('activity', $offset);

Load comma separated JSON fragments from region C<activity> or C<slowest>.

=head2 new

  my $board = Mojolicious::Plugin::Status::Scoreboard->new;
  my $board = Mojolicious::Plugin::Status::Scoreboard->new(52428800);

Construct a new L<Mojolicious::Plugin::Status::Scoreboard> object, size defaults to C<52428800> (50 MiB), which is enough
for 799 workers.

=head2 numbers

  my $numbers = $board->numbers;

Numbers of this process, need to be written to shared memory with L</"save">.

=head2 owned

  my $bool = $board->owned;

Check if this process has claimed a slot, which is not the case for forked processes.

=head2 release

  $board->release($pid);

Make the slot of a stopped worker available again. May only be called by the manager process.

=head2 reset

  $board->reset;

Ask all workers to reset their statistics, old values are ignored from now on.

=head2 save

  $board->save;

Write numbers to shared memory.

=head2 size

  my $size = $board->size;

Size of anonymous mapped memory in bytes.

=head2 slots

  my $slots = $board->slots;

Number of workers there is room for.

=head2 snapshot

  my $snapshot = $board->snapshot;

Merge the statistics of all workers.

=head2 store

  $board->store('activity', @json);

Replace JSON fragments in region C<activity> or C<slowest>, ignoring those there is no room for.

=head2 touch

  my $bool = $board->touch;

Update heartbeat and check if the statistics have to be L</"reset">, in which case it returns true.

=head2 watch

  $board->watch(10);

Ask all workers to publish their activity for this many seconds.

=head2 watched

  my $bool = $board->watched;

Check if workers should publish their activity.

=head1 SEE ALSO

L<Mojolicious::Plugin::Status>, L<Mojolicious>, L<Mojolicious::Guides>, L<https://mojolicious.org>.

=cut
