use Mojo::Base -strict;

# Server status ui for Playwright tests (t/ui_*.t.js)
use FindBin;
use lib "$FindBin::Bin/../../lib";

use Mojolicious::Lite;
use Mojo::Server::Daemon;

plugin Status => {return_to => 'home', slowest => 5};

get '/home' => {text => 'Home'} => 'home';

get '/hang' => sub {
  my $c = shift;
  $c->inactivity_timeout(3600);
  $c->render_later;
};

get '/code/:code' => sub {
  my $c = shift;
  $c->render(text => 'Code', status => $c->param('code'));
};

app->log->level('fatal');
my $daemon = Mojo::Server::Daemon->new(app => app, listen => ['http://*?fd=3'], silent => 1);
$daemon->run;
