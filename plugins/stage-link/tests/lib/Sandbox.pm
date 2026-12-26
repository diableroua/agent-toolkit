package Sandbox;

# Invented projects with settings and branches, and runs of the scripts.

use strict;
use warnings;
use Cwd ();
use Exporter 'import';
use File::Basename qw(dirname);
use File::Path qw(make_path);
use File::Spec ();
use File::Temp ();
use JSON::PP ();
use lib dirname(__FILE__) . '/../../scripts';
use StageLink::Branch ();
use StageLink::Stages ();

our @EXPORT = qw(repo git commit_file write_file read_file settings hook guard asked claude_runs later told script reviewed note plan_text pull_request $PLUGIN $HOME);
our $PLUGIN = File::Spec->rel2abs(dirname(__FILE__) . '/../..');
$PLUGIN = Cwd::abs_path($PLUGIN);

my $count = 0;
our $tmp = File::Temp->newdir;
our $HOME = Cwd::abs_path("$tmp");
if ($^O =~ /cygwin|msys/) { chomp($HOME = `cygpath -m -l '$HOME'`); chomp($PLUGIN = `cygpath -m '$PLUGIN'`) }
$ENV{HOME} = $HOME;
$ENV{CLAUDE_CONFIG_DIR} = "$HOME/claude folder";
$ENV{CLAUDE_PLUGIN_ROOT} = $PLUGIN;
$ENV{GIT_CONFIG_GLOBAL} = "$HOME/gitconfig";
$ENV{GIT_CONFIG_NOSYSTEM} = 1;
delete @ENV{qw(CLAUDE_PROJECT_DIR STAGE_LINK CLAUDE_CODE_PLUGIN_CACHE_DIR CLAUDE_CODE_SESSION_ID CLAUDE_CODE_ENTRYPOINT CI)};
write_file("$HOME/gitconfig", "[user]\n\tname = Test\n\temail = test\@example.com\n[init]\n\tdefaultBranch = main\n[core]\n\tautocrlf = false\n");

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
	open my $saved, '>&', \*STDERR;
	open STDERR, '>', File::Spec->devnull;
	open my $pipe, '-|', 'git', '-C', $dir, @args or die "git: $!";
	my $out = do { local $/; <$pipe> } // '';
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

# Settings of a project, or of the user without a folder: name => on.
sub settings {
	my ($dir, $file, %plugins) = @_;
	write_file(($dir ? "$dir/.claude" : $ENV{CLAUDE_CONFIG_DIR}) . "/$file.json",
		JSON::PP->new->pretty->canonical->encode({ enabledPlugins => { map { ("$_\@market" => $plugins{$_} ? JSON::PP::true : JSON::PP::false) } keys %plugins } }));
}

# A repository with one commit. By the process with all plugins, unless told otherwise.
sub repo {
	my (%plugins) = @_;
	my $dir = "$HOME/project " . ++$count;
	make_path($dir);
	git($dir, 'init', '-q');
	write_file("$dir/.git/info/exclude", ".claude/\n.superpowers/\n");
	commit_file($dir, 'price.js', "export const price = 1;\n", 'Start');
	%plugins = ((map { $_ => 1 } StageLink::Stages::plugins()), %plugins);
	delete @plugins{ grep { !defined $plugins{$_} } keys %plugins };
	settings($dir, 'settings.local', %plugins) if %plugins;
	return $dir;
}

# Whether hooks.json runs this script for such a call.
my $hooks;
sub registered {
	my ($script, $call) = @_;
	$hooks ||= JSON::PP->new->utf8->decode(read_file("$PLUGIN/hooks/hooks.json"))->{hooks};
	my $on = $call->{tool_name} // $call->{command_name} // '';
	my $command = ref $call->{tool_input} eq 'HASH' ? $call->{tool_input}{command} // '' : '';
	for my $entry (@{ $hooks->{ $call->{hook_event_name} } || [] }) {
		next if defined $entry->{matcher} && $on !~ /\A(?:$entry->{matcher})\z/;
		return 1 if grep { $_->{command} =~ m{/scripts/\Q$script\E\.pl"} && (!$_->{if} || $_->{if} eq "$on(git *)" && $command =~ /\bgit\b/) } @{ $entry->{hooks} };
	}
	return 0;
}

# Runs a hook as Claude Code does and returns its answer: {} when it is silent.
sub hook {
	my ($script, $dir, %call) = @_;
	return { broken => "hooks.json runs no $script.pl for $call{hook_event_name}" } if $call{hook_event_name} && !registered($script, \%call);
	my $input = write_file("$HOME/stdin", JSON::PP->new->utf8->encode({ session_id => 's1', cwd => $dir, %call }));
	local $ENV{CLAUDE_PROJECT_DIR} = $ENV{CLAUDE_PROJECT_DIR} // $dir;
	my ($out, $code) = run($dir, "$PLUGIN/scripts/$script.pl", $input, ($call{tool_name} // '') eq 'Agent' ? 'agent' : ());
	return { broken => "exit $code: $out" } if $code;
	return {} if $out eq '';
	my $answer = eval { JSON::PP->new->utf8->decode($out) } or return { broken => $out };
	my $own = $answer->{hookSpecificOutput} || {};
	return { broken => "wrong event: $out" } if %$own && $own->{hookEventName} ne $call{hook_event_name};
	return { %$own, defined $answer->{systemMessage} ? (systemMessage => $answer->{systemMessage}) : () };
}

sub guard {
	my ($dir, $command, %more) = @_;
	return hook('guard', $dir, hook_event_name => 'PreToolUse', tool_name => 'Bash', tool_use_id => 't1', tool_input => { command => $command }, %more);
}

# The question about a command, '' when there is none.
sub asked {
	my $answer = guard(@_);
	return $answer->{broken} if $answer->{broken};
	return '' if !%$answer;
	return ($answer->{permissionDecision} eq 'ask' ? '' : "$answer->{permissionDecision}: ") . $answer->{permissionDecisionReason};
}

# A git command as Claude runs it after a yes: hook, command, hook. Returns the
# question.
sub claude_runs {
	my ($dir, @args) = @_;
	my %call = (tool_use_id => 'run' . ++$count);
	my $question = asked($dir, "git @args", %call);
	git($dir, @args);
	my $after = guard($dir, "git @args", %call, hook_event_name => 'PostToolUse');
	die "$after->{broken}\n" if $after->{broken};
	return $question;
}

# Makes what is in the record $seconds old.
sub later {
	my ($dir, $seconds) = @_;
	(my $old = note($dir)) =~ s/^(\d+)/$1 - $seconds/gme;
	write_file("$dir/.git/stage-link/stages.tsv", $old);
}

# What GitHub says about a pull request: a command "gh" that knows one answer
# and writes down how it was called.
sub pull_request {
	my ($head, $branch, $base) = @_;
	my $bin = "$HOME/bin";
	if (!-e "$bin/gh") {
		write_file("$bin/gh", "#!/bin/sh\necho \"\$*\" >> '$HOME/gh.log'\ncat '$HOME/gh.answer'\n");
		chmod 0755, "$bin/gh";
		# The path as this Perl sees it, as a drive letter has a colon.
		my $path = $^O =~ /cygwin|msys/ ? `cygpath -u '$bin'` : $bin;
		chomp $path;
		$ENV{PATH} = "$path:$ENV{PATH}";
	}
	write_file("$HOME/gh.answer", defined $head ? "$head $branch $base\n" : '');
}

# What Claude is told when a skill begins, '' when nothing.
sub told {
	my ($dir, $skill, %more) = @_;
	my $answer = hook('begin', $dir, hook_event_name => 'PostToolUse', tool_name => 'Skill', tool_input => { skill => $skill }, %more);
	return $answer->{broken} // $answer->{additionalContext} // '';
}

sub script {
	my ($dir, @args) = @_;
	local $ENV{CLAUDE_CODE_SESSION_ID} = 's1';
	return run($dir, "$PLUGIN/scripts/stage.pl", File::Spec->devnull, @args);
}

sub run {
	my ($dir, $script, $input, @args) = @_;
	my $pid = open my $pipe, '-|';
	if (!$pid) {
		chdir $dir or die "$dir: $!";
		open STDIN, '<', $input;
		open STDERR, '>&', \*STDOUT;
		exec $^X, $script, @args;
	}
	my $out = do { local $/; <$pipe> } // '';
	close $pipe;
	return wantarray ? ($out, $? >> 8) : $out;
}

# A result as change-review (or another plugin) writes it.
sub reviewed {
	my ($dir, $status, $base, $head, $file) = @_;
	$file = "$dir/.git/" . ($file // 'change-review/reviews.tsv');
	write_file($file, (read_file($file) // '') . join("\t", time, $status, git($dir, 'rev-parse', $base), git($dir, 'rev-parse', $head), git($dir, 'rev-parse', "$head^{tree}")) . "\n");
}

sub note { return read_file("$_[0]/.git/stage-link/stages.tsv") // '' }

# A plan as Superpowers writes it, in our own words.
sub plan_text {
	my ($task) = @_;
	return "# Cart plan\n\nBuilt with superpowers:executing-plans.\n\n**Spec:** docs/specs/cart-design.md\n\n### Task 1: Cart\n" . ($task // '') . "\nText\n";
}

1;
