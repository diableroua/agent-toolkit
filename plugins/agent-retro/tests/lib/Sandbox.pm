package Sandbox;

# Invented projects and histories, and runs of the scripts. The scripts are
# copied beside a price list of their own, so that real prices may change.

use strict;
use warnings;
use Exporter 'import';
use File::Basename qw(dirname);
use File::Copy ();
use File::Path qw(make_path);
use File::Spec ();
use File::Temp ();
use lib dirname(__FILE__) . '/../../scripts';
use AgentRetro::Json qw(encode decode);
use AgentRetro::Project ();

our @EXPORT = qw(project git write_file read_file files_in session agent_file said reply calls result measure run_script script save data kept row $PLUGIN);
our $PLUGIN = File::Spec->rel2abs(dirname(__FILE__) . '/../..');

# Not "my": no sub uses it, so it would be deleted at once.
our $tmp = File::Temp->newdir;
my $home = "$tmp";
if ($^O =~ /cygwin|msys/) { chomp($home = `cygpath -m -l '$home'`) }
if ($^O eq 'darwin') { require Cwd; $home = Cwd::abs_path($home) }
$ENV{CLAUDE_CONFIG_DIR} = "$home/claude folder";
$ENV{GIT_CONFIG_GLOBAL} = "$home/gitconfig";
$ENV{GIT_CONFIG_NOSYSTEM} = 1;
$ENV{TZ} = 'UTC0';
delete @ENV{qw(CLAUDE_PLUGIN_DATA CLAUDE_PLUGIN_OPTION_MERGES CLAUDE_CODE_PLUGIN_CACHE_DIR)};
write_file("$home/gitconfig", "[user]\n\tname = Test\n\temail = test\@example.com\n[init]\n\tdefaultBranch = main\n");

my $scripts = "$home/plug in/scripts";
make_path("$scripts/AgentRetro");
for my $file (glob "'$PLUGIN/scripts/*.pl' '$PLUGIN/scripts/AgentRetro/*.pm'") {
	(my $name = $file) =~ s{.*/scripts/}{};
	File::Copy::copy($file, "$scripts/$name") or die "$name: $!";
}
write_file("$home/plug in/prices.json", <<'PRICES');
{ "date": "2026-03-01", "source": "invented", "us": 1.5, "models": {
	"claude-test-1": { "input": 1, "output": 10, "read": 0.1, "write_5m": 2, "write_1h": 4, "fast": 3 },
	"claude-test-2": { "input": 100, "output": 1000, "read": 10, "write_5m": 200, "write_1h": 400, "over": { "tokens": 1000, "factor": 2 } }
} }
PRICES

sub data { return "$ENV{CLAUDE_CONFIG_DIR}/plugins/data/agent-retro-test" }

sub write_file {
	my ($path, $text) = @_;
	make_path(dirname($path));
	open my $out, '>:raw', $path or die "$path: $!";
	print {$out} $text;
	close $out;
	return $path;
}

sub read_file {
	my ($path) = @_;
	open my $in, '<:raw', $path or return undef;
	local $/;
	return <$in>;
}

sub files_in {
	my ($dir) = @_;
	my @files;
	require File::Find;
	File::Find::find({ no_chdir => 1, wanted => sub { push @files, $_ if -f } }, $dir) if -d $dir;
	return sort @files;
}

sub git {
	my ($dir, @args) = @_;
	system('git', '-C', $dir, @args) == 0 or die "git @args failed";
}

sub project {
	my ($name) = @_;
	my $dir = "$home/$name";
	make_path($dir);
	git($dir, 'init', '-q');
	return $dir;
}

# A main transcript. A record is a hash, or a string that is written as it is.
sub session {
	my ($dir, $id, @records) = @_;
	(my $folder = $dir) =~ s/[^A-Za-z0-9]/-/g;
	return write_records($dir, "$ENV{CLAUDE_CONFIG_DIR}/projects/$folder/$id.jsonl", @records);
}

sub agent_file {
	my ($main, $id, $about, @records) = @_;
	(my $folder = $main) =~ s/\.jsonl\z//;
	write_file("$folder/subagents/agent-$id.meta.json", encode($about)) if $about;
	my $dir = decode((split /\n/, read_file($main))[0])->{cwd};
	return write_records($dir, "$folder/subagents/agent-$id.jsonl", map { ref $_ ? { isSidechain => 1, %$_ } : $_ } @records);
}

sub write_records {
	my ($dir, $file, @records) = @_;
	(my $line = join "\0", map { ref $_ ? encode({ cwd => $dir, version => '9.0.0', %$_ }) : $_ } @records) =~ s/\n/ /g;
	(my $text = "$line\0") =~ s/\0/\n/g;
	return write_file($file, $text);
}

# "10:00" is a time of 10 March 2026, UTC. Longer texts are whole times.
sub stamp { return $_[0] =~ /T/ ? $_[0] : "2026-03-10T$_[0]" . ($_[0] =~ /:.*:/ ? '' : ':00') . '.000Z' }

sub said {
	my ($time, $text, %more) = @_;
	return { type => 'user', timestamp => stamp($time), origin => { kind => 'human' }, message => { role => 'user', content => $text }, %more };
}

# A line of a reply. Tokens: [input, output, read, written for 5 minutes, for an hour].
sub reply {
	my ($time, $id, $tokens, %more) = @_;
	my ($input, $output, $read, $short, $long) = map { $_ // 0 } @$tokens[0 .. 4];
	my $content = delete $more{content} // [{ type => 'text', text => 'Done' }];
	my $model = delete $more{model} // 'claude-test-1';
	my %usage = (input_tokens => $input, output_tokens => $output, cache_read_input_tokens => $read, cache_creation_input_tokens => $short + $long,
		cache_creation => { ephemeral_5m_input_tokens => $short, ephemeral_1h_input_tokens => $long }, %{ delete $more{usage} || {} });
	return { type => 'assistant', timestamp => stamp($time), message => { id => $id, model => $model, role => 'assistant',
		stop_reason => delete $more{stop} // 'end_turn', content => $content, usage => \%usage }, %more };
}

sub calls {
	my ($id, $tool, %input) = @_;
	return stop => 'tool_use', content => [{ type => 'tool_use', id => $id, name => $tool, input => \%input }];
}

sub result {
	my ($time, $id, $text, $error, %more) = @_;
	return { type => 'user', timestamp => stamp($time), message => { role => 'user',
		content => [{ type => 'tool_result', tool_use_id => $id, content => $text, $error ? (is_error => 1) : () }] }, %more };
}

sub run_script {
	my ($name, $input, @args) = @_;
	write_file("$home/stdin", $input);
	my $pid = open my $pipe, '-|';
	if (!$pid) {
		open STDIN, '<', "$home/stdin";
		open STDERR, '>&', \*STDOUT;
		exec $^X, "$scripts/$name", @args;
	}
	local $/;
	my $out = <$pipe> // '';
	close $pipe;
	return wantarray ? ($out, $? >> 8) : $out;
}

sub script { return "$scripts/$_[0]" }

sub measure {
	my ($dir, @args) = @_;
	return scalar run_script('measure.pl', '', '--data', data(), '--project', $dir, @args);
}

# Saves a retro; without a head there is no experiment.
sub save {
	my ($dir, $text, @args) = @_;
	$text = "Experiment: none\n\n$text" if !@args && $text =~ m{^\s*+(?!\w+:)\S};
	return scalar run_script('save.pl', $text, '--data', data(), '--project', $dir, @args);
}

# The folder where the plugin keeps what it knows of a project, and its retros.
sub kept {
	my ($dir) = @_;
	my $store = AgentRetro::Project::store(data(), (AgentRetro::Project::roots($dir))[0]);
	return wantarray ? AgentRetro::Project::retros($store) : $store;
}

# The cells of the first row of a summary that begins with this cell.
sub row {
	my ($summary, $first) = @_;
	return $summary =~ /^`\Q$first\E` \| (.*)$/m || $summary =~ /^\Q$first\E \| (.*)$/m ? $1 : undef;
}

1;
