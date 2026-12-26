package Sandbox;

# Invented projects and histories, and runs of the scripts.

use strict;
use warnings;
use Exporter 'import';
use File::Basename qw(dirname);
use File::Path qw(make_path);
use File::Spec ();
use File::Temp ();
use lib dirname(__FILE__) . '/../../scripts';
use SpecSync::Json qw(encode decode);

our @EXPORT = qw(project git commit_file write_file read_file session said claude calls tool chain stamp run_script script gather intent run_of data report agent_stops home);
my $SCRIPTS = File::Spec->rel2abs(dirname(__FILE__) . '/../../scripts');

# Not "my": no sub uses it, so it would be deleted at once.
our $tmp = File::Temp->newdir;
my $home = "$tmp";
if ($^O =~ /cygwin|msys/) { chomp($home = `cygpath -m -l '$home'`) }
if ($^O eq 'darwin') { require Cwd; $home = Cwd::abs_path($home) }
$ENV{CLAUDE_CONFIG_DIR} = "$home/claude folder";
$ENV{GIT_CONFIG_GLOBAL} = "$home/gitconfig";
$ENV{GIT_CONFIG_NOSYSTEM} = 1;
$ENV{TZ} = 'UTC0';
delete @ENV{qw(CLAUDE_PLUGIN_DATA CLAUDE_CODE_PLUGIN_CACHE_DIR)};
write_file("$home/gitconfig", "[user]\n\tname = Test\n\temail = test\@example.com\n[init]\n\tdefaultBranch = main\n[core]\n\tautocrlf = false\n");

sub home { return $home }
sub data { return "$ENV{CLAUDE_CONFIG_DIR}/plugins/data/spec-sync-test" }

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

# "05 10:00" is a time of March 2026, UTC; with seconds if they matter.
sub stamp {
	my ($day, $time) = split ' ', $_[0];
	return "2026-03-${day}T$time" . ($time =~ /:.*:/ ? '' : ':00') . ($time =~ /\./ ? 'Z' : '.000Z');
}

sub commit_file {
	my ($dir, $time, $path, $text) = @_;
	write_file("$dir/$path", $text) if defined $text;
	local @ENV{qw(GIT_AUTHOR_DATE GIT_COMMITTER_DATE)} = (stamp($time)) x 2;
	git($dir, 'add', '-A');
	git($dir, 'commit', '-q', '-m', "Change $path");
	chomp(my $commit = `git -C "$dir" rev-parse HEAD`);
	return $commit;
}

# A main transcript. A record is a hash, or a string that is written as it is.
sub session {
	my ($dir, $id, @records) = @_;
	(my $folder = $dir) =~ s/[^A-Za-z0-9]/-/g;
	return write_records("$ENV{CLAUDE_CONFIG_DIR}/projects/$folder/$id.jsonl", $dir, @records);
}

sub write_records {
	my ($file, $dir, @records) = @_;
	(my $line = join "\0", map { ref $_ ? encode({ cwd => $dir, %$_ }) : $_ } @records) =~ s/\n/ /g;
	(my $text = "$line\0") =~ s/\0/\n/g;
	return write_file($file, $text);
}

sub said {
	my ($time, $text, %more) = @_;
	return { type => 'user', timestamp => stamp($time), origin => { kind => 'human' }, promptSource => 'typed',
		message => { role => 'user', content => $text }, %more };
}

sub claude {
	my ($time, $text, %more) = @_;
	my $stop = delete $more{stop} // 'end_turn';
	return { type => 'assistant', timestamp => stamp($time), message => { role => 'assistant', stop_reason => $stop,
		content => [{ type => 'text', text => $text }] }, %more };
}

# A call of a tool by Claude.
sub calls {
	my ($time, $name, $id) = @_;
	return { type => 'assistant', timestamp => stamp($time), message => { role => 'assistant', stop_reason => 'tool_use',
		content => [{ type => 'tool_use', id => $id // 't1', name => $name, input => {} }] } };
}

# The result of a tool: its text, and what the program noted beside it.
sub tool {
	my ($time, $text, $note, %more) = @_;
	my %block = (type => 'tool_result', tool_use_id => delete $more{id} // 't1', content => $text, delete $more{error} ? (is_error => 1) : ());
	return { type => 'user', timestamp => stamp($time), toolUseResult => $note, message => { role => 'user', content => [\%block] }, %more };
}

# Gives records ids, each following the one before it, or the one that "after"
# names. "id" names a record, "after => undef" begins a conversation.
my $ids = 0;
sub chain {
	my $last;
	return map {
		my %record = %$_;
		my $up = exists $record{after} ? delete $record{after} : $last;
		$last = delete $record{id} // 'u' . ++$ids;
		{ uuid => $last, parentUuid => $up, %record };
	} @_;
}

sub script { return "$SCRIPTS/$_[0]" }

sub run_script {
	my ($name, $input, @args) = @_;
	write_file("$home/stdin", ref $input ? encode($input) : $input);
	my $pid = open my $pipe, '-|';
	if (!$pid) {
		open STDIN, '<', "$home/stdin";
		open STDERR, '>&', \*STDOUT;
		exec $^X, script($name), @args;
	}
	local $/;
	my $out = <$pipe> // '';
	close $pipe;
	return wantarray ? ($out, $? >> 8) : $out;
}

sub gather {
	my ($dir, @args) = @_;
	return scalar run_script('gather.pl', '', '--data', data(), '--project', $dir, @args);
}

sub run_of { return $_[0] =~ /^Run: (.*)$/m ? $1 : die "no run: $_[0]" }

# All that the requirements-writer gets to read.
sub intent {
	my ($printed) = @_;
	my ($folder) = $printed =~ /^Material: (.*)$/m or die "no material: $printed";
	return join '', map { read_file($_) } sort glob "'$folder/part-*.md'";
}

# A report as the hook keeps it.
my $reports = 0;
sub report {
	my ($run, $agent, $task, $text, $used) = @_;
	return write_file(sprintf('%s/reports/20260320-%06d-%s-a.md', $run, ++$reports, $agent),
		"Agent: $agent\nPrompt: $task\nEnded: x\nUsed: " . ($used // 'yes') . "\n\n$text\n");
}

# Lets an agent end: its transcript, then the hook.
sub agent_stops {
	my ($agent, $records, %call) = @_;
	my $file = write_records("$home/agent.jsonl", $home, map { ref $_ ? { isSidechain => 1, %$_ } : $_ } @$records);
	return scalar run_script('keep-report.pl', { hook_event_name => 'SubagentStop', agent_type => "spec-sync:$agent", agent_id => 'a1b2c3d4e5',
		agent_transcript_path => $file, %call });
}

1;
