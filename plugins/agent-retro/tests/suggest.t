use strict;
use warnings;
use FindBin ();
use lib "$FindBin::Bin/lib";
use Test::More;
use Sandbox;
use AgentRetro::Json qw(encode decode);

$ENV{CLAUDE_PLUGIN_DATA} = data();

# What Claude is told by the hook, '' when it is silent.
sub hook {
	my ($dir, %more) = @_;
	my ($out, $code) = run_script('suggest.pl', encode({ hook_event_name => 'SessionStart', cwd => $dir, %more }));
	return "EXIT $code" if $code;
	return '' if $out eq '';
	my $answer = eval { decode($out)->{hookSpecificOutput} } or return "BROKEN $out";
	is($answer->{hookEventName}, $more{hook_event_name} // 'SessionStart', 'names its event');
	return $answer->{additionalContext};
}

sub merges {
	my ($dir, $count, $name) = @_;
	for (1 .. $count) {
		git($dir, 'checkout', '-q', '-b', 'work');
		git($dir, 'commit', '-q', '--allow-empty', '-m', 'Work');
		git($dir, 'commit', '-q', '--allow-empty', '-m', 'More work');
		git($dir, 'checkout', '-q', 'main');
		git($dir, 'merge', '-q', '--no-ff', '-m', $name // 'Merge work', 'work');
		git($dir, 'branch', '-q', '-D', 'work');
	}
}

# As if the plugin had come to the project at another time, before any merge.
sub came {
	my ($dir, $time) = @_;
	write_file(kept($dir) . '/first-seen.json', encode({ until => $time, tips => [] }));
}

my $dir = project('shop');
git($dir, 'commit', '-q', '--allow-empty', '-m', 'Start');
$ENV{CLAUDE_PLUGIN_OPTION_MERGES} = 3;

subtest 'silent until there are enough merges' => sub {
	{
		# Later than the hook, as those of the same second can seem to be.
		local @ENV{qw(GIT_AUTHOR_DATE GIT_COMMITTER_DATE)} = ((time + 60) . ' +0000') x 2;
		merges($dir, 3);
	}
	is(hook($dir), '', 'the first time it only notes the day');
	is(hook($dir), '', 'merges from before do not count, whatever their date');
	came($dir, time - 86400);
	$ENV{CLAUDE_PLUGIN_OPTION_MERGES} = 4;
	is(hook($dir), '', 'one too few');
	git($dir, 'commit', '-q', '--allow-empty', '-m', 'A commit is no merge');
	is(hook($dir), '', 'nor are commits');
	git($dir, 'commit', '-q', '--allow-empty', '-m', 'A squashed pull request (#12)');
};

subtest 'silent when it should not speak' => sub {
	is(hook($dir, agent_id => 'a1'), '', 'to an agent');
	{
		local $ENV{CLAUDE_PLUGIN_OPTION_MERGES} = 0;
		is(hook($dir), '', 'switched off');
	}
	is((run_script('suggest.pl', 'not JSON'))[1], 0, 'a strange input stops nothing');
	is(scalar run_script('suggest.pl', 'not JSON'), '', 'and says nothing');
	my $plain = data() . '/../no repository';
	write_file("$plain/a.txt", '');
	is(hook($plain), '', 'outside git');
	ok(!-e kept($plain), 'and nothing is kept');
};

subtest 'speaks once' => sub {
	# Several sessions can begin at the same moment.
	my $call = write_file(data() . '/call', encode({ hook_event_name => 'PostToolUse', tool_name => 'Bash', cwd => $dir }));
	my @hooks = map { open my $pipe, '-|', "\"$^X\" \"" . script('suggest.pl') . "\" < \"$call\"" or die $!; $pipe } 1 .. 6;
	my @said = grep { $_ ne '' } map { local $/; my $pipe = $_; <$pipe> // '' } @hooks;
	is(scalar @said, 1, 'one of six hooks at once');
	my $answer = decode($said[0])->{hookSpecificOutput};
	is($answer->{hookEventName}, 'PostToolUse', 'names its event');
	like($answer->{additionalContext}, qr{^4 merges since agent-retro was installed\. .*/agent-retro:retro.* Do not start it unasked}, 'three merges and a squashed request');
	merges($dir, 1);
	is(hook($dir), '', 'not a second time');
};

subtest 'and again after a retro' => sub {
	# All commits have one date, so only the commits themselves tell what is new.
	my $second = time;
	local @ENV{qw(GIT_AUTHOR_DATE GIT_COMMITTER_DATE)} = ("$second +0000") x 2;
	merges($dir, 2);
	session($dir, 'aaaaaaaa-1', said('10:00', 'Go'));
	measure($dir);
	save($dir, 'Report');
	my ($retro) = kept($dir);
	# As if the retro had been in the second of the merges.
	my $file = kept($dir) . "/retros/$retro->{name}.json";
	write_file($file, encode({ %$retro, until => $second }));
	$ENV{CLAUDE_PLUGIN_OPTION_MERGES} = 1;
	is(hook($dir), '', 'merges of the same second before the retro do not count again');
	merges($dir, 1);
	like(hook($dir), qr/^1 merges since the last retro/, 'one of the same second after it does');

	# The end of an older period: the second itself belongs to the next one.
	write_file($file, encode({ %$retro, until => $second + 1, tips => [] }));
	is(hook($dir), '', 'without the commits the time decides: older ones do not count');
	write_file($file, encode({ %$retro, until => $second - 1, tips => ['0' x 39 . '1'] }));
	like(hook($dir), qr/^\d+ merges/, 'commits that are gone do no harm');
};

subtest 'a retro saved while the hook runs' => sub {
	my $other = project('race');
	git($other, 'commit', '-q', '--allow-empty', '-m', 'Start');
	session($other, 'bbbbbbbb-1', said('10:00', 'Go'));
	merges($other, 1);
	my $call = write_file(data() . '/call', encode({ hook_event_name => 'SessionStart', cwd => $other }));
	for my $round (1 .. 4) {
		came($other, 1_700_000_000 + $round);
		measure($other, '--all');
		my @hooks = map { open my $pipe, '-|', "\"$^X\" \"" . script('suggest.pl') . "\" < \"$call\"" or die $!; $pipe } 1 .. 3;
		save($other, "Report $round");
		for my $pipe (@hooks) { my @rest = <$pipe> }
		is(scalar(my @all = kept($other)), $round, 'is kept');
	}
};

subtest 'a broken note of the first day' => sub {
	my $other = project('broken');
	git($other, 'commit', '-q', '--allow-empty', '-m', 'Start');
	$ENV{CLAUDE_PLUGIN_OPTION_MERGES} = 1;
	my $file = kept($other) . '/first-seen.json';
	my $call = write_file(data() . '/call', encode({ hook_event_name => 'SessionStart', cwd => $other }));
	for my $text ('', '{"until": 17', '[]') {
		write_file($file, $text);
		my @hooks = map { open my $pipe, '-|', "\"$^X\" \"" . script('suggest.pl') . "\" < \"$call\"" or die $!; $pipe } 1 .. 4;
		is(join('', map { local $/; my $pipe = $_; <$pipe> // '' } @hooks), '', "'$text' counts as none, for several hooks at once");
		cmp_ok(eval { decode(read_file($file))->{until} } // 0, '>=', time - 60, 'and is written anew');
	}
	is_deeply([files_in(scalar kept($other))], [$file], 'whole, and nothing beside it');
	git($other, 'commit', '-q', '--allow-empty', '-m', 'Request (#1)');
	like(hook($other), qr/^1 merges since agent-retro was installed/, 'from then on merges count');
};

subtest 'ten without a setting' => sub {
	delete $ENV{CLAUDE_PLUGIN_OPTION_MERGES};
	my $other = project('other');
	git($other, 'commit', '-q', '--allow-empty', '-m', 'Start');
	hook($other);
	came($other, time - 86400);
	git($other, 'commit', '-q', '--allow-empty', '-m', "Request (#$_)") for 1 .. 9;
	is(hook($other), '', 'nine are not enough');
	git($other, 'commit', '-q', '--allow-empty', '-m', 'Request (#10)');
	like(hook($other), qr/^10 merges/);
};

subtest 'light' => sub {
	unlike(read_file("$PLUGIN/scripts/suggest.pl"), qr{History|session_files|projects}, 'it has no way to the history');
	my $start = time;
	hook($dir) for 1 .. 5;
	cmp_ok(time - $start, '<=', 10, 'five runs, with a wide margin for a slow computer');
};

done_testing();
