package Sandbox;

# Temporary repositories, transcripts and runs of the scripts.

use strict;
use warnings;
use Cwd qw(abs_path);
use Exporter 'import';
use File::Basename qw(dirname);
use File::Path qw(make_path);
use File::Spec ();
use File::Temp ();
use JSON::PP ();
use lib dirname(__FILE__) . '/../../scripts';
use ChangeReview::Git ();

our @EXPORT = qw(repo git commit_file write_file read_file run_script guard transcript user_says stamp_of $SCRIPTS);
our $SCRIPTS = File::Spec->rel2abs(dirname(__FILE__) . '/../../scripts');

my $home = File::Temp->newdir;
my $gitconfig = "$home/gitconfig";
write_file($gitconfig, "[user]\n\tname = Test\n\temail = test\@example.com\n[init]\n\tdefaultBranch = main\n[core]\n\tautocrlf = false\n");
$ENV{GIT_CONFIG_GLOBAL} = $gitconfig;
$ENV{GIT_CONFIG_NOSYSTEM} = 1;
$ENV{CLAUDE_CONFIG_DIR} = "$home/claude";
# Material of a run without --out must not stay in the real temporary folder.
$ENV{TMPDIR} = "$home";
delete $ENV{CHANGE_REVIEW_GUARD};
my @keep = ($home);

sub write_file {
	my ($path, $text) = @_;
	make_path(dirname($path));
	open my $out, '>:raw', $path or die "$path: $!";
	print {$out} $text;
	close $out;
}

sub read_file {
	my ($path) = @_;
	open my $in, '<:raw', $path or return undef;
	local $/;
	return <$in>;
}

sub git {
	my ($dir, @args) = @_;
	open my $saved, '>&', \*STDERR;
	open STDERR, '>', '/dev/null';
	open my $pipe, '-|', 'git', '-C', $dir, @args or die "git: $!";
	local $/;
	my $out = <$pipe> // '';
	close $pipe;
	my $failed = $?;
	open STDERR, '>&', $saved;
	die "git @args failed\n" if $failed;
	$out =~ s/\s+\z//;
	return $out;
}

sub commit_file {
	my ($dir, $path, $text, $message) = @_;
	write_file("$dir/$path", $text);
	git($dir, 'add', '-A');
	git($dir, 'commit', '-q', '-m', $message // "Change $path");
	return git($dir, 'rev-parse', 'HEAD');
}

# A repository with one commit on main that is also on its remote.
sub repo {
	my ($name) = @_;
	my $tmp = File::Temp->newdir;
	push @keep, $tmp;
	# As Claude Code writes it: C:/... on Windows, not /tmp/...
	my $dir = ChangeReview::Git::native(abs_path("$tmp")) . '/' . ($name // 'shop');
	make_path($dir);
	git($dir, 'init', '-q');
	git($tmp, 'init', '-q', '--bare', 'remote.git');
	git($dir, 'remote', 'add', 'origin', '../remote.git');
	commit_file($dir, 'price.js', "export const price = 1;\n", 'Start');
	git($dir, 'push', '-q', '-u', 'origin', 'main');
	return $dir;
}

sub run_script {
	my ($dir, $name, $input, @args) = @_;
	my $in = "$home/stdin";
	write_file($in, $input);
	my $pid = open my $pipe, '-|';
	if (!$pid) {
		chdir $dir;
		open STDIN, '<', $in;
		open STDERR, '>&', \*STDOUT;
		exec $^X, "$SCRIPTS/$name", @args;
	}
	local $/;
	my $out = <$pipe> // '';
	close $pipe;
	return ($out, $? >> 8);
}

# The question the merge guard asks about a command, or '' when it is silent.
sub guard {
	my ($dir, $command, $tool) = @_;
	my $call = { tool_name => $tool // 'Bash', tool_input => { command => $command }, cwd => $dir };
	my ($out) = run_script($dir, 'guard-merge.pl', JSON::PP->new->utf8->encode($call));
	return '' if $out eq '';
	my $answer = eval { JSON::PP->new->utf8->decode($out)->{hookSpecificOutput} } or return "BROKEN OUTPUT: $out";
	return "NOT A QUESTION: $out" if $answer->{permissionDecision} ne 'ask';
	return $answer->{permissionDecisionReason};
}

sub stamp_of {
	my @t = gmtime $_[0];
	return sprintf '%04d-%02d-%02dT%02d:%02d:%02d.000Z', $t[5] + 1900, $t[4] + 1, @t[3, 2, 1, 0];
}

sub user_says {
	my ($text, %more) = @_;
	return {
		type => 'user', timestamp => stamp_of(time + 5), isSidechain => JSON::PP::false,
		origin => { kind => 'human' }, promptSource => 'typed',
		message => { role => 'user', content => $text }, %more,
	};
}

sub transcript {
	my ($dir, $session, @records) = @_;
	# One dash for a letter, however many bytes it has.
	utf8::decode($dir);
	(my $slug = $dir) =~ s/[^A-Za-z0-9]/-/g;
	my $json = JSON::PP->new->utf8->canonical;
	my $file = "$ENV{CLAUDE_CONFIG_DIR}/projects/$slug/$session.jsonl";
	write_file($file, join '', map { (ref $_ ? $json->encode({ cwd => $dir, %$_ }) : $_) . "\n" } @records);
	return $file;
}

1;
